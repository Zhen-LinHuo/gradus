;;; tests/storage.scm — storage preparation tests.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (srfi srfi-1)
             (gradus wizard)
             (gradus storage))

(define runner (test-runner-simple))
(test-runner-current runner)

  (define (lvm-answers bootloader)
    (list (cons 'storage '((disk . "/dev/vda")
                           (volume-group . "vg0")
                           (volumes ((name . "root") (size . "100%FREE")))))
          (cons 'boot (list (cons 'bootloader bootloader)))))

  (define efi-commands (lvm-commands (lvm-answers 'grub-efi)))
  (define bios-commands (lvm-commands (lvm-answers 'grub-bios)))

  (test-equal "an EFI LVM target keeps an ESP first"
    '("parted" "-s" "/dev/vda" "mklabel" "gpt"
      "mkpart" "ESP" "fat32" "1MiB" "1025MiB"
      "set" "1" "esp" "on"
      "mkpart" "pv" "ext4" "1025MiB" "100%"
      "set" "2" "lvm" "on")
    (list-ref efi-commands 0))

  ;; A GPT disk needs somewhere for GRUB's core image under BIOS, and that is
  ;; the BIOS boot partition, not an ESP: without it grub-install stops with
  ;; "embedding is not possible" after the system has already been written.
  (test-equal "a BIOS LVM target gets a BIOS boot partition instead"
    '("parted" "-s" "/dev/vda" "mklabel" "gpt"
      "mkpart" "biosboot" "ext4" "1MiB" "2MiB"
      "set" "1" "bios_grub" "on"
      "mkpart" "pv" "ext4" "2MiB" "100%"
      "set" "2" "lvm" "on")
    (list-ref bios-commands 0))

  (test-assert "a BIOS LVM target creates no ESP file system"
    (not (any (lambda (command) (eq? (string->symbol (car command)) 'mkfs.vfat))
              bios-commands)))

  (test-assert "the volume group is created on the second partition"
    (member '("vgcreate" "vg0" "/dev/vda2") efi-commands))

  (test-assert "the root volume takes the remaining space"
    (member '("lvcreate" "-y" "-n" "root" "-l" "100%FREE" "vg0") efi-commands))

  (test-assert "the root volume is formatted by label"
    (member '("mkfs.ext4" "-q" "-F" "-L" "gradus-root" "/dev/mapper/vg0-root")
            efi-commands))

  (test-equal "an EFI layout puts the ESP first, then swap, then root"
    '(("ESP" "fat32" 1 1025) ("swap" "linux-swap" 1025 5121)
      ("root" "ext4" 5121 "100%"))
    (simple-layout '((storage (disk . "/dev/vda") (esp-size . 1024)
                              (swap-size . 4096) (root-size . 0))
                     (boot (bootloader . grub-efi)))))

  (test-equal "a BIOS layout starts with a 1 MiB BIOS Boot partition"
    '(("biosboot" #f 1 2) ("root" "ext4" 2 8002))
    (simple-layout '((storage (disk . "/dev/vda") (swap-size . 0)
                              (root-size . 8000))
                     (boot (bootloader . grub-bios)))))

  (test-equal "the parted command carries the sizes and the flags"
    '("-s" "/dev/vda" "mklabel" "gpt"
      "mkpart" "ESP" "fat32" "1MiB" "1025MiB" "set" "1" "esp" "on"
      "mkpart" "swap" "linux-swap" "1025MiB" "5121MiB"
      "mkpart" "root" "ext4" "5121MiB" "100%")
    (parted-arguments
     "/dev/vda"
     (simple-layout '((storage (disk . "/dev/vda") (esp-size . 1024)
                               (swap-size . 4096) (root-size . 0))
                      (boot (bootloader . grub-efi))))))

  ;; msdos has no BIOS boot partition: GRUB embeds itself in the gap after the
  ;; MBR, so the root starts at 1 MiB and the table is written as msdos.
  (test-equal "an msdos layout has no BIOS boot partition"
    '(("root" "ext4" 1 "100%"))
    (simple-layout '((storage (disk . "/dev/vda") (swap-size . 0)
                              (table-type . msdos))
                     (boot (bootloader . grub-bios)))))

  (test-equal "an msdos partition table is written with primary syntax"
    '("-s" "/dev/vda" "mklabel" "msdos"
      "mkpart" "primary" "ext4" "1MiB" "100%")
    (parted-arguments
     "/dev/vda"
     (simple-layout '((storage (disk . "/dev/vda") (swap-size . 0)
                               (table-type . msdos))
                      (boot (bootloader . grub-bios))))
     #:table 'msdos))

  (test-equal "the swap default follows the memory, capped at 8 GiB"
    '(1024 2048 8192 8192)
    (map default-swap-size '(512 2048 8192 65536)))

  (test-equal "the storage answer carries the sizes and encryption"
    '(1024 2048 0 luks)
    (let ((answer (storage-answers 'simple "/dev/vda"
                                   #:esp-size 1024 #:swap-size 2048
                                   #:root-size 0
                                   #:encryption '((mode . luks)
                                                  (passphrase . "secret")))))
      (list (assq-ref answer 'esp-size) (assq-ref answer 'swap-size)
            (assq-ref answer 'root-size)
            (assq-ref (assq-ref answer 'encryption) 'mode))))

;; --- additional disks -------------------------------------------------

;; `mounts' takes its entries directly after the key: wrapping them in one
;; more list would make the value a list of lists, and no entry would be
;; found at all.
(define mounts-storage
  '((mode . simple) (disk . "/dev/vda")
    (mounts ((device . "/dev/vdb") (erase . #t)
             (partitions ((mount-point . "/gnu") (size . 1024)
                          (filesystem . "btrfs"))
                         ((mount-point . "/data") (size . 0)
                          (filesystem . "ext4"))))
            ((device . "/dev/vdc") (erase . #t)
             (partitions ((mount-point . "/home") (size . 512)
                          (filesystem . "ext4")))))))

(test-equal "a mount label stays short enough for a file system to keep"
  "gradus-m1" (mount-label 1))

(test-equal "partitions are labelled in declaration order"
  '(("gradus-m1" . "/gnu") ("gradus-m2" . "/data") ("gradus-m3" . "/home"))
  (map (lambda (labelled)
         (cons (car labelled)
               (assq-ref (cdr labelled) 'mount-point)))
       (mount-partitions mounts-storage)))

(test-equal "partitions are grouped per disk, so each disk is written once"
  '(2 1)
  (map length (mount-partition-groups mounts-storage)))

(test-equal "a sized partition becomes a parted row"
  '(("m1" #f 1 1025))
  (mount-layout '(((mount-point . "/gnu") (size . 1024)))))

(test-equal "a partition of size 0 takes the rest of the disk"
  '(("m1" #f 1 1025) ("m2" #f 1025 "100%"))
  (mount-layout '(((mount-point . "/gnu") (size . 1024))
                  ((mount-point . "/data") (size . 0)))))

(test-assert "only the last partition may take the rest of the disk"
  (catch #t
    (lambda ()
      (mount-layout '(((mount-point . "/gnu") (size . 0))
                      ((mount-point . "/data") (size . 100))))
      #f)
    (lambda args #t)))

(test-equal "the partition table reaches the parted invocation"
  '("-s" "/dev/vdb" "mklabel" "msdos")
  (take (parted-arguments "/dev/vdb" '() #:table "msdos") 4))

(test-equal "the partition table defaults to gpt"
  '("-s" "/dev/vdb" "mklabel" "gpt")
  (take (parted-arguments "/dev/vdb" '()) 4))


;; --- the system disk's erase consent ------------------------------------

;; The refusal paths must not touch a real disk, so the commands are stubbed
;; here: `run-command' answers what blkid would (a parameter decides whether
;; the disk carries a signature), and `run-command/stream' records what it
;; was asked to run and reports success.  Each variable is set through the
;; module, which patches every importer of it.
(define %utils (resolve-interface '(gradus utils)))
(define %commands '())
(define %signature-status (make-parameter 1))

(variable-set! (module-variable %utils 'run-command/stream)
               (lambda (program . args)
                 (set! %commands (cons (cons program args) %commands))
                 0))
(variable-set! (module-variable %utils 'run-command)
               (lambda (program . args)
                 (values (%signature-status) "")))

(define simple-answers
  '((storage (mode . simple) (disk . "/dev/vda"))
    (boot (bootloader . grub-efi))))

(define lvm-consent-answers
  '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
             (volumes ((name . "root"))))
    (boot (bootloader . grub-efi))))

;; Guarantee 1 of docs/contract.md: the system disk is written only under its
;; own erase consent, on the simple path and the LVM path alike.
(test-assert "a system disk that carries a file system is refused without its erase consent"
  (parameterize ((%signature-status 0))
    (catch #t
      (lambda ()
        (prepare-simple simple-answers)
        #f)
      (lambda args #t))))

(test-assert "and the LVM path refuses it too"
  (parameterize ((%signature-status 0))
    (catch #t
      (lambda ()
        (prepare-target lvm-consent-answers)
        #f)
      (lambda args #t))))

(test-assert "the erase flag consents to writing a signed system disk"
  (parameterize ((%signature-status 0))
    (set! %commands '())
    (catch #t
      (lambda ()
        (prepare-target
         '((storage (mode . simple) (disk . "/dev/vda") (erase . #t))
           (boot (bootloader . grub-efi))))
        #t)
      (lambda args
        ;; Whatever stops the run afterwards -- a missing mkfs tool on this
        ;; host, say -- the consent guard is not what stopped it: parted ran.
        (any (lambda (command) (string=? (car command) "parted")) %commands)))))

(test-assert "a disk without a signature is partitioned without consent"
  (parameterize ((%signature-status 1))
    (set! %commands '())
    (catch #t
      (lambda ()
        (prepare-simple simple-answers)
        #t)
      (lambda args
        (any (lambda (command) (string=? (car command) "parted")) %commands)))))

;; --- the LVM path follows the answers -----------------------------------

(test-assert "the LVM path creates the swap volume before the root"
  (let* ((commands
          (lvm-commands
           '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
                      (swap-size . 4096) (volumes ((name . "root"))))
             (boot (bootloader . grub-efi)))))
         (index (lambda (name)
                  (list-index (lambda (command)
                                (and (equal? (car command) "lvcreate")
                                     (member name command)))
                              commands))))
    (and (member (list "lvcreate" "-y" "-n" "swap" "-L" "4096MiB" "vg0")
                 commands)
         (member (list "mkswap" "-L" "gradus-swap"
                       "/dev/mapper/vg0-swap")
                 commands)
         (member (list "lvcreate" "-y" "-n" "root" "-l" "100%FREE" "vg0")
                 commands)
         (< (index "swap") (index "root")))))

(test-assert "the LVM root is formatted with the answers' file system"
  (member (list "mkfs.btrfs" "-f" "-L" "gradus-root" "/dev/mapper/vg0-root")
          (lvm-commands
           '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
                      (filesystem . "btrfs") (volumes ((name . "root"))))
             (boot (bootloader . grub-efi))))))

(test-assert "the LVM ESP follows esp-size and the root follows root-size"
  (let ((commands
         (lvm-commands
          '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
                     (esp-size . 2048) (root-size . 32768)
                     (volumes ((name . "root") (size . "100%FREE"))))
            (boot (bootloader . grub-efi))))))
    (and (member '("parted" "-s" "/dev/vda" "mklabel" "gpt"
                   "mkpart" "ESP" "fat32" "1MiB" "2049MiB"
                   "set" "1" "esp" "on"
                   "mkpart" "pv" "ext4" "2049MiB" "100%"
                   "set" "2" "lvm" "on")
                 commands)
         (member (list "lvcreate" "-y" "-n" "root" "-L" "32768MiB" "vg0")
                 commands))))

;; The contract key wins over the size in the volume entry the wizard writes;
;; with no contract key the entry's own size is the fallback.
(test-assert "the contract root-size wins over the volume entry's size"
  (member (list "lvcreate" "-y" "-n" "root" "-L" "32768MiB" "vg0")
          (lvm-commands
           '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
                      (root-size . 32768)
                      (volumes ((name . "root") (size . 20480))))
             (boot (bootloader . grub-efi))))))

(test-assert "with no contract size the root follows the volume entry"
  (member (list "lvcreate" "-y" "-n" "root" "-L" "20480MiB" "vg0")
          (lvm-commands
           '((storage (mode . lvm) (disk . "/dev/vda") (volume-group . "vg0")
                      (volumes ((name . "root") (size . 20480))))
             (boot (bootloader . grub-efi))))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))