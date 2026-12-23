;;; The settings screen's blocks are built from the answers, by the page that
;;; owns each value (docs/pages.md, "The summary block").
(use-modules (srfi srfi-1) (srfi srfi-64) (srfi srfi-13) (ice-9 format)
             (gradus summary) (gradus pages) (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (value-of rows key)
  (let ((row (assoc key rows)))
    (and row (cdr row))))

;; Every page that has something to say contributes a block, in a stable
;; order, and each block names the page it opens.  The last two blocks are
;; the settings screen's own (docs/pages.md, "The settings screen"): they are
;; not decisions about the machine's shape, so they open nothing and say so
;; with an empty page name.
(let ((blocks (summary-blocks '() 1)))
  (test-equal "the settings screen has one block per editable page and two of its own"
    10 (length blocks))
  (test-equal "and they open the pages they stand for"
    '("locale" "source" "desktop" "storage" "boot" "software" "network" "users"
      "" "")
    (map cadr blocks))
  (test-equal "the settings screen's own blocks are named"
    '("Additional files" "Scripts")
    (map car (list-tail blocks 8)))
  (test-assert "every block has a heading"
    (every (lambda (block) (and (string? (car block)) (not (string-null? (car block)))))
           blocks)))

;; With no answers the blocks say so rather than inventing values.
(let ((storage (caddr (assoc "Storage" (map (lambda (b) (list (car b) (cadr b) (caddr b)))
                                           (summary-blocks '() 1))))))
  (test-equal "an unanswered storage says the disk is not set"
    "not set" (value-of storage "Disk"))
  (test-equal "and the erase consent defaults to no"
    "no" (value-of storage "Erase target")))

;; With answers, the block reflects them — this is the whole point of the
;; summary being the proposal.
(let ((answers
       '((profile . "desktop")
         (host-name . "workstation")
         (keyboard . "gb")
         (timezone . "Europe/London")
         (ntp (policy . daemon) (servers "0.pool.ntp.org"))
         (desktop (environments gnome sway))
         (storage (disk . "/dev/vda") (filesystem . "ext4")
                  (root-size . 0) (table-type . gpt) (swap-size . 0)
                  (erase . #t))
         (boot (bootloader . grub-efi) (kernel . linux-libre)
               (timeout . 5) (stop-at-menu . #t))
         (network (management . static) (interface . "eno1")
                  (address . "192.0.2.10/24"))
         (users ((name . "alice")))
         (root-ssh . key-only)
         (root-ssh-keys "ssh-ed25519 AAAA alice@w"))))
  (let ((blocks (summary-blocks answers 1)))
    (define (rows-of heading)
      (caddr (assoc heading (map (lambda (b) (list (car b) (cadr b) (caddr b))) blocks))))
    (test-equal "the locale block shows the keyboard"
      "gb" (value-of (rows-of "Localisation") "Keyboard"))
    (test-equal "and the timezone" "Europe/London"
      (value-of (rows-of "Localisation") "Timezone"))
    (test-equal "the desktop block lists the environments"
      "gnome, sway" (value-of (rows-of "Desktop") "Environments"))
    (test-equal "the storage block names the disk"
      "/dev/vda" (value-of (rows-of "Storage") "Disk"))
    (test-equal "and says the target will be erased"
      "yes" (value-of (rows-of "Storage") "Erase target"))
    (test-equal "the summary shows the effective wait" "Wait indefinitely"
      (value-of (rows-of "Boot") "Menu timeout"))
    (test-assert "the boot summary offers no generation retention"
      (not (assoc "Keep generations" (rows-of "Boot"))))
    (test-equal "the network block shows static addressing"
      "192.0.2.10/24" (value-of (rows-of "Network") "Addressing"))
    (test-equal "the users block names the administrator"
      "alice" (value-of (rows-of "Users") "Administrator"))
    (test-equal "the software block is the derived profile"
      "desktop" (value-of (rows-of "Software") "Profile"))))

;; A block that cannot be opened says so.
(let ((read-only (make-summary "Live environment" "" '(("Firmware" . "BIOS")) #t)))
  (test-assert "a read-only summary is marked" (summary-read-only? read-only))
  (test-equal "and opens no page" "" (summary-page read-only)))

;; The settings screen shows the files and the scripts before Install, because
;; both act on the target without a page of their own to go back to
;; (docs/pages.md, "The settings screen").
(let ((files (summary-files
              '((files ((source . "ca.pem")
                        (destination . "/etc/ssl/certs/ca.pem")
                        (mode . "644"))
                       ((source . "https://example.net/key")
                        (destination . "/etc/ssh/keys/alice")
                        (owner . "alice")))))))
  (test-equal "the files block names every destination"
    "(\"/etc/ssl/certs/ca.pem\" \"/etc/ssh/keys/alice\")"
    (format #f "~s" (map car files)))
  (test-assert "and says where the content comes from"
    (string-contains (cdr (assoc "/etc/ssl/certs/ca.pem" files)) "ca.pem"))
  (test-assert "and shows the mode and the owner it will apply"
    (and (string-contains (cdr (assoc "/etc/ssl/certs/ca.pem" files)) "644")
         (string-contains (cdr (assoc "/etc/ssh/keys/alice" files)) "alice"))))

(let ((none (summary-files '()))
      (scripts (summary-scripts '((scripts (pre-install . "/repo/probe.sh"))))))
  (test-equal "an absent file list says none" "none" (cdr (assoc "Files" none)))
  (test-equal "a pre-install script is named"
    "/repo/probe.sh" (cdr (assoc "Pre-install" scripts)))
  (test-equal "and an absent post-install script says none"
    "none" (cdr (assoc "Post-install" scripts))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
