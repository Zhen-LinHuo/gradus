;;; tests/wizard.scm — the page flow, independent of any front-end.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-1)
             (srfi srfi-64)
             (gradus answers)
             (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(define w (make-wizard))

(test-equal "the first step is language"
  'language (wizard-step w))

(test-equal "a fresh wizard has no answers"
  0 (length (wizard-answers w)))

(test-equal "next moves through the steps in order"
  '(review users network boot software desktop source storage locale
    language)
  (let loop ((current w) (seen '()))
    (if (wizard-complete? current)
        seen
        (loop (wizard-next current) (cons (wizard-step current) seen)))))

(test-equal "back moves one step up"
  'locale (wizard-step (wizard-back (wizard-next (wizard-next w)))))

(test-assert "back at the first step stays there"
  (eq? 'language (wizard-step (wizard-back w))))

(test-assert "next at the last step stays there"
  (let ((at-end (wizard-next (wizard-next (wizard-next (wizard-next
                   (wizard-next (wizard-next (wizard-next (wizard-next
                     (wizard-next (wizard-next w))))))))))))
    (and (wizard-complete? at-end) (eq? at-end (wizard-next at-end)))))

(test-equal "set records the answer"
  '((host-name . "vm0"))
  (wizard-answers (wizard-set (make-wizard) 'host-name "vm0")))

(test-equal "set replaces an earlier answer"
  '((host-name . "vm1"))
  (wizard-answers (wizard-set (wizard-set (make-wizard) 'host-name "vm0")
                              'host-name "vm1")))

(test-assert "the interface language is state, not an answer"
  (not (assq 'ui-language (wizard-answers (wizard-set-language (make-wizard) 0)))))

(test-equal "the language survives navigation"
  0 (wizard-language (wizard-next (wizard-set-language (make-wizard) 0))))

(test-equal "the storage answer names its disk"
  "/dev/vdb"
  (assq-ref (storage-answers 'simple "/dev/vdb") 'disk))

(test-equal "an lvm storage answer carries a volume group"
  "vg0"
  (assq-ref (storage-answers 'lvm "/dev/vdb") 'volume-group))

(test-assert "the answers the wizard collects validate"
  (let* ((wizard (wizard-set (wizard-set (make-wizard)
                                         'storage
                                         '((mode . simple) (disk . "/dev/vda")))
                             'users
                             '(((name . "user") (group . "users")))))
         (answers (with-defaults (wizard-answers wizard))))
    (validate-answers answers)
    #t))


;; A wizard that has been through every page must produce answers the
;; validator accepts: the pages may not smuggle front-end state (the interface
;; language, the "I have reviewed this" flag) into the answer file.
(test-assert "a fully answered wizard validates"
  (let ((w (make-wizard)))
    (for-each (lambda (pair)
                (set! w (wizard-set w (car pair) (cdr pair))))
              `((keyboard . "us") (timezone . "UTC") (locale . "en_US.utf8")
                (ntp . #t) (host-name . "vm0")
                (storage . ((mode . simple) (disk . "/dev/vda")))
                (boot . ((bootloader . grub-efi) (timeout . 5)))
                (software . ((extra-packages)))
                (network . ((management . dhcp)))
                (users . (((name . "user") (group . "users"))))))
    (validate-answers (with-defaults (wizard-answers w)))
    #t))

(test-equal "the default bootloader follows the firmware"
  (if (file-exists? "/sys/firmware/efi") 'grub-efi 'grub-bios)
  (firmware-bootloader))

;; --- schema version 2, as the pages now emit it ------------------------

(test-equal "the wizard declares schema version 2"
  2 (assq-ref (with-defaults '()) 'schema-version))

;; The two keys every answer file needs, which the pages supply on the way
;; through; the wizard itself only fills in what no page asks about.
(define base-answers
  (quote ((storage (mode . simple) (disk . "/dev/vda"))
          (users ((name . "tester") (group . "users"))))))

(test-assert "an NTP policy and a root SSH policy validate"
  (validate-answers
   (with-defaults
    (append base-answers
            (quote ((ntp (policy . daemon) (servers . ("0.pool.ntp.org")))
                    (root-ssh . key-only)
                    (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation")))))))

(test-assert "an NTP policy that installs no service validates"
  (validate-answers
   (with-defaults (append base-answers (quote ((ntp (policy . off))))))))

(test-assert "a key-only root policy without a key is refused"
  (catch #t
    (lambda ()
      (validate-answers
       (with-defaults (append base-answers (quote ((root-ssh . key-only))))))
      #f)
    (lambda args #t)))


(test-equal "the storage answer carries a partition table and mount options"
  '(msdos "noatime")
  (let ((answer (storage-answers 'simple "/dev/vda"
                                 #:table-type 'msdos
                                 #:options "noatime")))
    (list (assq-ref answer 'table-type) (assq-ref answer 'options))))

(test-equal "an empty mount option is left out rather than stored empty"
  '()
  (let ((answer (storage-answers 'simple "/dev/vda" #:options "")))
    (filter (lambda (pair) (eq? (car pair) 'options)) answer)))

(test-equal "the disks beyond the system one travel with the storage answer"
  1
  (let* ((entry (list (cons 'device "/dev/sdb") (cons 'erase #t)
                      (cons 'partitions
                            (list (list (cons 'mount-point "/gnu")
                                        (cons 'size 0)
                                        (cons 'filesystem "btrfs"))))))
         (storage (storage-answers 'simple "/dev/vda" #:mounts (list entry))))
    (length (assq-ref storage 'mounts))))

(test-assert "a storage answer without the new keys still validates"
  (validate-answers
   (with-defaults
    (append (filter (lambda (pair) (not (eq? (car pair) 'storage)))
                    base-answers)
            (list (cons 'storage
                        (storage-answers 'simple "/dev/vda")))))))


(exit (if (zero? (test-runner-fail-count runner)) 0 1))
