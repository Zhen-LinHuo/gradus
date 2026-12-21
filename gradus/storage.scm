;;; gradus/storage.scm — device discovery for the storage step.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus storage)
  #:use-module (gradus utils)
  #:use-module (gradus answers)
  #:use-module (gradus fs)
  #:use-module (ice-9 match)
  #:use-module (ice-9 optargs)
  #:use-module (ice-9 string-fun)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (ice-9 rdelim)
  #:use-module (srfi srfi-11)
  #:export (simple-layout
            parted-arguments
            disk-busy?
            disk-busy-reason
            partition-name
            mount-label
            mount-layout
            mount-partitions
            mount-partition-groups
            prepare-mounts
            lvm-commands
            prepare-target
            prepare-simple))

(define (partition-name disk number)
  "Return the device name of partition NUMBER on DISK.  Disks whose name ends
in a digit (loop0, nvme0n1) use a p separator; classical names do not."
  (if (char-numeric? (string-ref disk (- (string-length disk) 1)))
      (string-append disk "p" (number->string number))
      (string-append disk (number->string number))))

(define (mount-label index)
  "The label of the INDEXth partition created for an additional disk.  The
label is the contract between this module, which writes it, and the
declaration, which mounts by it; it is kept short because ext4 and vfat
truncate labels."
  (string-append "gradus-m" (number->string index)))

(define (mount-partition-groups storage)
  "Walk storage.mounts in declaration order and return its partitions grouped
per entry, each group a list of (cons LABEL PARTITION) pairs.  Both the
storage step and the renderer walk this, so a partition can never be created
under one label and mounted under another."
  (let loop ((entries (or (and storage (assq-ref storage 'mounts)) '()))
             (index 1)
             (acc '()))
    (if (null? entries)
        (reverse acc)
        (let ((partitions (or (assq-ref (car entries) 'partitions) '())))
          (let walk ((rest partitions) (i index) (out '()))
            (if (null? rest)
                (loop (cdr entries) i (cons (reverse out) acc))
                (walk (cdr rest)
                      (+ i 1)
                      (cons (cons (mount-label i) (car rest)) out))))))))

(define (mount-partitions storage)
  "Every partition of storage.mounts as (cons LABEL PARTITION) pairs, in
declaration order."
  (append-map identity (mount-partition-groups storage)))

(define (disk-busy-reason disk)
  "Why DISK must not be written to, or #f when it may be.

The answer is a phrase, not a boolean: an operator told only `the target disk
is in use' cannot tell whether to unmount something, to pick another disk, or
to stop installing onto the medium they booted from, and those are three
different responses.  The evidence is what the kernel reports — the mount
table, the kernel command line, and whether the device is removable — because
a live medium names itself in none of these consistently."
  (let* ((name (car (last-pair (string-split disk #\/))))
         (mounts (if (file-exists? "/proc/mounts")
                     (call-with-input-file "/proc/mounts"
                       (lambda (port) (read-string port)))
                     ""))
         (cmdline (if (file-exists? "/proc/cmdline")
                      (call-with-input-file "/proc/cmdline" read-string)
                      ""))
         (removable (format #f "/sys/block/~a/removable" name)))
    (cond
     ((string-contains mounts disk)
      (format #f "~a is mounted" disk))
     ((string-contains mounts (string-append "/dev/" name))
      (format #f "a partition of ~a is mounted" disk))
     ((string-contains cmdline (string-append "root=/dev/" name))
      (format #f "~a holds the live medium's root" disk))
     ((and (file-exists? removable)
           (equal? (string-trim-both
                    (call-with-input-file removable read-line))
                   "1"))
      (format #f "~a is a removable device" disk))
     (else #f))))

(define (disk-busy? disk)
  "Whether DISK, or any of its partitions, is mounted or holds the live medium.
Installing onto the medium the installer is running from destroys the session
and is always a mistake, so this is checked before anything is written."
  (and (disk-busy-reason disk) #t))

(define (storage-option answers key default)
  "An option from the storage section of ANSWERS, or DEFAULT."
  (or (assq-ref (assq-ref answers 'storage) key) default))

(define (parted-size n)
  "A size for parted, in MiB."
  (format #f "~aMiB" n))

(define (table-name value)
  "The partition-table name as a string.  Answers carry a symbol (contract),
a page may carry the string it rendered, and parted wants a string."
  (cond ((symbol? value) (symbol->string value))
        ((string? value) value)
        (else "gpt")))

(define (simple-layout answers)
  "The partitions to create, as (name type start end).  The layout follows the
bootloader and the sizes the operator chose; END is `100%' for a root that
takes the rest of the disk."
  (let* ((efi? (eq? (assq-ref (assq-ref answers 'boot) 'bootloader) 'grub-efi))
         (table (table-name (storage-option answers 'table-type 'gpt)))
         (msdos? (equal? table "msdos"))
         (esp (if efi? (storage-option answers 'esp-size 1024) 0))
         (swap (storage-option answers 'swap-size 0))
         (root (storage-option answers 'root-size 0))
         ;; A GPT disk keeps room for a BIOS boot partition; an msdos disk has
         ;; no such partition, because GRUB embeds itself in the gap after the
         ;; MBR, which is why the root may not start before 1 MiB there.
         (after-first (cond (efi? (+ 1 esp))
                            (msdos? 1)
                            (else 2))))
    (append
     (cond (efi?
            (list (list "ESP" "fat32" 1 (+ 1 esp))))
           (msdos? '())
           (else
            (list (list "biosboot" #f 1 2))))
     (if (> swap 0)
         (list (list "swap" "linux-swap" after-first (+ after-first swap)))
         '())
     (let ((root-start (+ after-first (if (> swap 0) swap 0))))
       (list (list "root" "ext4" root-start
                   (if (> root 0) (+ root-start root) "100%")))))))

(define* (parted-arguments disk layout #:key (table "gpt"))
  "The parted invocation that creates LAYOUT on DISK, with partition table
TABLE.  A machine whose firmware cannot read GPT asks for msdos, and the
answer file says so."
  (let* ((table (table-name table))
         (msdos? (equal? table "msdos")))
    (append
     (list "-s" disk "mklabel" table)
     (append-map
      (lambda (partition)
        ;; let*, not let: STOP is computed from END, and parallel bindings
        ;; would leave it unbound.
        (let* ((name (first partition))
               (type (second partition))
               (start (third partition))
               (end (fourth partition))
               (stop (if (equal? end "100%") "100%" (parted-size end))))
          (append
           ;; msdos calls a partition primary/logical/extended and takes no
           ;; label; GPT takes a name, and a file-system hint after it.
           (if msdos?
               (list "mkpart" "primary" (or type "ext4")
                     (parted-size start) stop)
               (if type
                   (list "mkpart" name type (parted-size start) stop)
                   (list "mkpart" name (parted-size start) stop)))
           (cond ((string=? name "ESP")
                  ;; The flag that tells firmware "this is the ESP" exists on
                  ;; GPT only; on msdos the same partition is marked bootable.
                  (list "set" "1" (if msdos? "boot" "esp") "on"))
                 ((and (string=? name "biosboot") (not msdos?))
                  (list "set" "1" "bios_grub" "on"))
                 (else '())))))
      layout))))

(define (prepare-simple answers)
  "Partition and format the target described by a `simple' storage answer,
then return the label-keyed device map of what was created.  The layout
follows the bootloader; the sizes follow the answers; encryption, when asked
for, is LUKS1 because GRUB has to read the root file system at boot."
  (let* ((storage (assq-ref answers 'storage))
         (disk (assq-ref storage 'disk))
         (efi? (eq? (assq-ref (assq-ref answers 'boot) 'bootloader) 'grub-efi))
         (swap (storage-option answers 'swap-size 0))
         (encryption (assq-ref storage 'encryption))
         (erase (assq-ref storage 'erase))
         (layout (simple-layout answers))
         (partitions (map (lambda (p) (first p)) layout))
         (index-of (lambda (name)
                     (+ 1 (list-index (lambda (p) (string=? p name)) partitions))))
         (root-part (partition-name disk (index-of "root")))
         (swap-part (and (> swap 0)
                         (partition-name disk (index-of "swap"))))
         (first-part (partition-name disk 1)))
    (let ((reason (disk-busy-reason disk)))
      (when reason
        (error (string-append "the target disk will not be written to: " reason)
               disk)))
    ;; The system disk is written only under its own consent, as every data
    ;; disk in prepare-mounts is (docs/contract.md, guarantee 1): a disk that
    ;; already carries a file system is refused unless its erase flag says
    ;; otherwise, and one consent never covers two.
    (when (and (not erase) (disk-signature? disk))
      (error (string-append "the disk already carries a file system; "
                            "set erase to #t for this disk, or adopt it "
                            "as a data volume instead")
             disk))
    (unless (zero? (apply run-command/stream "parted"
                          (parted-arguments
                           disk layout
                           #:table (table-name
                                    (storage-option answers 'table-type 'gpt)))))
      (error "partitioning failed" disk))
    (run-command/stream "partprobe" disk)
    (run-command/stream "udevadm" "settle")
    (when efi?
      (unless (zero? (run-command/stream "mkfs.vfat" "-n" "GRADUS-ESP" first-part))
        (error "mkfs.vfat failed" first-part)))
    (when swap-part
      (unless (zero? (run-command/stream "mkswap" "-L" "gradus-swap" swap-part))
        (error "mkswap failed" swap-part)))
    (let* ((fs (or (assq-ref storage 'filesystem) (fs-default)))
           (row (or (fs-lookup fs) (error "unknown file system" fs)))
           (root-device
            (if encryption
               (let* ((name (or (assq-ref encryption 'name) "cryptroot"))
                      (mapper (string-append "/dev/mapper/" name))
                      (passphrase (or (assq-ref encryption 'passphrase) "")))
                 (with-secret-file
                  passphrase
                  (lambda (key-file)
                    (unless (zero? (run-command/stream
                                    "cryptsetup" "luksFormat" "--type" "luks1"
                                    "--batch-mode" "--key-file" key-file
                                    root-part))
                      (error "cryptsetup luksFormat failed" root-part))
                    (unless (zero? (run-command/stream
                                    "cryptsetup" "open" "--key-file" key-file
                                    root-part name))
                      (error "cryptsetup open failed" root-part))))
                 mapper)
               root-part)))
      (let* ((tool (car (fs-capability-mkfs row)))
             (_ (unless (zero? (status:exit-val
                                (system* "sh" "-c"
                                         (format #f "command -v ~a" tool))))
                  (error (format #f
                                 "~a is not installed on this system; choose another filesystem or add its package to the image"
                                 tool))))
             (command (fs-mkfs-command row "gradus-root" root-device)))
        (unless (zero? (apply run-command/stream command))
          (error (format #f "~a failed" (car command)) root-device)))
      (append
       (fs-blkid-map (append (if efi? (list first-part) '())
                             (if swap-part (list swap-part) '())))
       (fs-root-identify row root-device "gradus-root")
       ;; render needs the underlying partition for mapped-device, which blkid
       ;; cannot tell from the mapper's own label.
       (if encryption
           (let-values (((status output)
                         (run-command "cryptsetup" "luksUUID" root-part)))
             (unless (zero? status)
               (error "cryptsetup luksUUID failed" root-part))
             (list (cons "gradus-crypt"
                         (list (cons 'device root-part)
                               (cons 'type "crypto_LUKS")
                               (cons 'uuid (string-trim-both output))))))
           '())))))

(define (volume-group storage)
  "Return the volume group named by STORAGE, defaulting to \"vg0\"."
  (or (assq-ref storage 'volume-group) "vg0"))

(define (lvm-commands answers)
  "Return the list of commands that prepare an LVM target described by ANSWERS.
The disk gets one physical-volume partition and, before it, whatever the
firmware needs to start the machine: an ESP under UEFI, a BIOS boot partition
under BIOS — GRUB cannot embed its core image in a GPT disk without one, and
without it the install stops at `grub-install: embedding is not possible'.
The ESP ends where the answers' esp-size says, and the physical volume
follows it.  Inside the volume group the swap volume is created before the
root, so the root's request for the remaining space leaves room for it, and
both follow the sizes the answers name.  The root is formatted with the file
system and the label the answers chose, the way the simple layout is.
Nothing here touches a data volume: those are adopted by the declaration,
never created."
  (let* ((storage (assq-ref answers 'storage))
         (efi? (eq? (assq-ref (assq-ref answers 'boot) 'bootloader) 'grub-efi))
         (disk (assq-ref storage 'disk))
         (vg (volume-group storage))
         (esp-size (storage-option answers 'esp-size 1024))
         (esp (partition-name disk 1))
         (pv (partition-name disk 2))
         (swap (storage-option answers 'swap-size 0))
         (root-size (storage-option answers 'root-size 0))
         (volumes (or (assq-ref storage 'volumes) '()))
         (root (or (find (lambda (v) (equal? (assq-ref v 'name) "root")) volumes)
                   (error "an LVM target needs a volume named root")))
         (row (fs-lookup (or (assq-ref storage 'filesystem) (fs-default))))
         (esp-end (+ 1 esp-size)))
    (append
     (list (if efi?
               (list "parted" "-s" disk "mklabel" "gpt"
                     "mkpart" "ESP" "fat32" "1MiB" (parted-size esp-end)
                     "set" "1" "esp" "on"
                     "mkpart" "pv" "ext4" (parted-size esp-end) "100%"
                     "set" "2" "lvm" "on")
               (list "parted" "-s" disk "mklabel" "gpt"
                     "mkpart" "biosboot" "ext4" "1MiB" "2MiB"
                     "set" "1" "bios_grub" "on"
                     "mkpart" "pv" "ext4" "2MiB" "100%"
                     "set" "2" "lvm" "on"))
           (list "partprobe" disk)
           (list "udevadm" "settle"))
     (if efi? (list (list "mkfs.vfat" "-n" "GRADUS-ESP" esp)) '())
     (list (list "pvcreate" "-y" pv)
           (list "vgcreate" vg pv))
     (map (lambda (volume)
            (list "lvcreate" "-y" "-n" (assq-ref volume 'name)
                  "-L" (or (assq-ref volume 'size) "100%FREE") vg))
          (remove (lambda (v) (equal? (assq-ref v 'name) "root")) volumes))
     ;; The swap volume comes before the root, whose request for the
     ;; remaining space has to leave room for it; the label is the one the
     ;; declaration declares the swap space by.
     (if (> swap 0)
         (list (list "lvcreate" "-y" "-n" "swap"
                     "-L" (parted-size swap) vg)
               (list "mkswap" "-L" "gradus-swap"
                     (string-append "/dev/mapper/" vg "-swap")))
         '())
     (list
      ;; The contract key wins over the size in the volume entry the wizard
      ;; writes; the entry's own size, when it names a number of MiB, is the
      ;; fallback, and past both the root takes the rest of the group.
      (cond ((> root-size 0)
             (list "lvcreate" "-y" "-n" "root"
                   "-L" (parted-size root-size) vg))
            ((and (integer? (assq-ref root 'size))
                  (> (assq-ref root 'size) 0))
             (list "lvcreate" "-y" "-n" "root"
                   "-L" (parted-size (assq-ref root 'size)) vg))
            (else
             (list "lvcreate" "-y" "-n" "root"
                   "-l" "100%FREE" vg)))
      (fs-mkfs-command row
                       (or (assq-ref root 'label) "gradus-root")
                       (string-append "/dev/mapper/" vg "-root"))))))

(define (prepare-lvm answers)
  "Prepare the LVM target described by ANSWERS and return its device map.
The system disk is written only under its own consent, as every data disk in
prepare-mounts is: a disk that already carries a file system is refused
unless its erase flag says otherwise, and one consent never covers two.
The root's mkfs tool is looked for before anything is written, so a missing
tool refuses the install instead of failing half way through the layout."
  (let* ((storage (assq-ref answers 'storage))
         (disk (assq-ref storage 'disk))
         (vg (volume-group storage))
         (esp (partition-name disk 1))
         (root (string-append "/dev/mapper/" vg "-root"))
         (erase (assq-ref storage 'erase)))
    (let ((reason (disk-busy-reason disk)))
      (when reason
        (error (string-append "the target disk will not be written to: " reason)
               disk)))
    (when (and (not erase) (disk-signature? disk))
      (error (string-append "the disk already carries a file system; "
                            "set erase to #t for this disk, or adopt it "
                            "as a data volume instead")
             disk))
    (let* ((fs (or (assq-ref storage 'filesystem) (fs-default)))
           (row (or (fs-lookup fs) (error "unknown file system" fs)))
           (tool (car (fs-capability-mkfs row))))
      (unless (zero? (status:exit-val
                      (system* "sh" "-c"
                               (format #f "command -v ~a" tool))))
        (error (format #f
                       "~a is not installed on this system; choose another filesystem or add its package to the image"
                       tool))))
    (for-each (lambda (command)
                (unless (zero? (apply run-command/stream command))
                  (error "storage command failed" command)))
              (lvm-commands answers))
    (fs-blkid-map (if (eq? (assq-ref (assq-ref answers 'boot) 'bootloader)
                          'grub-efi)
                      (list esp root)
                      (list root)))))


(define (mount-layout partitions)
  "Convert the partitions of one mounts entry into parted rows: a name, no
file system type (the type is chosen by mkfs, not by parted), a start in MiB
and an end.  A size of 0 means the rest of the disk, which only the last
partition may ask for."
  (let loop ((rest partitions) (at 1) (index 1) (acc '()))
    (if (null? rest)
        (reverse acc)
        (let* ((partition (car rest))
               (size (or (assq-ref partition 'size) 0))
               (name (format #f "m~a" index)))
          (when (and (= size 0) (pair? (cdr rest)))
            (answers-error
             (format #f "only the last partition of a disk may take the rest of the disk, but ~a does"
                     (assq-ref partition 'mount-point))))
          (let ((end (if (> size 0) (+ at size) "100%")))
            (loop (cdr rest)
                  (if (number? end) end at)
                  (+ index 1)
                  (cons (list name #f at end) acc)))))))

(define (disk-signature? device)
  "Whether DISK already carries a partition table or a file system.  A disk
that does needs the consent of its own erase flag before anything writes to
it."
  (let-values (((status output) (run-command "blkid" device)))
    (zero? status)))

(define (create-subvolumes labelled)
  "Create the btrfs subvolumes declared by the partition LABELLED.  A
subvolume only exists inside a mounted file system, so the partition is
mounted briefly, the subvolumes are created, and it is unmounted again."
  (let* ((partition (cdr labelled))
         (subvolumes (assq-ref partition 'subvolumes))
         (type (assq-ref partition 'filesystem)))
    (when (and subvolumes (string=? (or type "") "btrfs"))
      (let* ((device (car labelled))
             (work (string-append (or (getenv "TMPDIR") "/tmp")
                                  "/gradus-subvol-"
                                  (number->string (getpid)))))
        (system* "mkdir" "-p" work)
        (unless (zero? (run-command/stream "mount" device work))
          (error "could not mount the file system to create its subvolumes"
                 device))
        (catch #t
          (lambda ()
            (for-each
             (lambda (sub)
               (unless (zero? (run-command/stream
                               "btrfs" "subvolume" "create"
                               (string-append work "/" (assq-ref sub 'name))))
                 (error "could not create the subvolume" (assq-ref sub 'name))))
             subvolumes))
          (lambda args
            (system* "umount" work)
            (apply throw args)))
        (system* "umount" work)))))

(define (prepare-mounts answers)
  "Partition, format and label every disk named by storage.mounts, and return
the label-keyed device map of what was created.  Each disk is written only
under its own consent: a disk that already carries a file system is refused
unless its erase flag says otherwise, and one consent never covers two."
  (let* ((storage (assq-ref answers 'storage))
         (entries (or (assq-ref storage 'mounts) '()))
         (groups (mount-partition-groups storage)))
    (apply
     append
     (map
      (lambda (entry group)
        (let* ((device (assq-ref entry 'device))
               (erase (assq-ref entry 'erase))
               (table (let ((value (assq-ref entry 'table-type)))
                        (if value (symbol->string value) "gpt")))
               (partitions (assq-ref entry 'partitions)))
          (when (disk-busy? device)
            (error (string-append "the disk will not be written to: "
                                  (or (disk-busy-reason device) "in use"))
                   device))
          (when (and (not erase) (disk-signature? device))
            (error (string-append "the disk already carries a file system; "
                                  "set erase to #t for this disk, or adopt it "
                                  "as a data volume instead")
                   device))
          (unless (zero? (apply run-command/stream "parted"
                                (parted-arguments device
                                                  (mount-layout partitions)
                                                  #:table table)))
            (error "parted failed" device))
          ;; parted writes a table; the kernel does not know about the new
          ;; partitions until it is told, and mkfs on a node that does not
          ;; exist yet is the failure this pair avoids in prepare-simple.
          (run-command/stream "partprobe" device)
          (run-command/stream "udevadm" "settle")
          (let* ((created (map (lambda (labelled index)
                                 (partition-name device index))
                               group
                               (iota (length group) 1))))
            (for-each
             (lambda (labelled device-path)
               (let* ((partition (cdr labelled))
                      (type (assq-ref partition 'filesystem))
                      (row (and type (fs-lookup type)))
                      (label (car labelled)))
                 (unless row
                   (answers-error
                    (format #f "unknown filesystem: ~a" type)))
                 (unless (zero? (apply run-command/stream
                                       (fs-mkfs-command row label device-path)))
                   (error "mkfs failed" device-path))))
             group created)
            (for-each create-subvolumes group)
            (fs-blkid-map created))))
      entries groups))))

(define (prepare-target answers)
  "Prepare the target described by ANSWERS and return its device map.  The
storage mode decides how the target is laid out; data volumes are adopted, not
created."
  (let ((mode (assq-ref (assq-ref answers 'storage) 'mode)))
    (append
     (cond
      ((eq? mode 'simple) (prepare-simple answers))
      ((eq? mode 'lvm) (prepare-lvm answers))
      (else (error "unsupported storage mode" mode)))
     (prepare-mounts answers))))
