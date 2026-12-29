;;; tests/serialize.scm — the generated declaration must stand on its own.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (ice-9 textual-ports)
             (srfi srfi-1)
             (gnu system file-systems)
             (gnu bootloader)
             (gnu bootloader grub)
             (gnu system keyboard)
             (gnu services)
             (gnu services networking)
             (gnu system shadow)
             (gnu system)
             (gnu system mapped-devices)
             (gnu system uuid)
             ((guix utils) #:select (call-with-temporary-directory))
             ((guix build utils) #:select (with-directory-excursion))
             ((guix packages) #:select (package-name package-version))
             ((gnu packages base) #:select (hello))
             ((gradus answers) #:select (read-answers validate-answers))
             ((gradus render) #:select (answer-package-names render-answers))
             (gradus serialize))

(define runner (test-runner-simple))
(test-runner-current runner)

(define answers
  '((schema-version . 1)
    (profile . "headless")
    (host-name . "vm0")
    (timezone . "UTC")
    (keyboard . "us")
    (ntp . #t)
    (locale . "en_US.utf8")
    (storage (mode . simple) (disk . "/dev/vda"))
    (boot (bootloader . grub-efi) (timeout . 5))
    (users ((name . "tester") (group . "users")
            (password . "$6$abcdefgh$3rj1vTLX64btReFsM4MQ22otcD40l7vbtw7qCyr0dxc4kxNmgx53xVM8gWiLYbCqTHTbXFaVFU7ZT28pnvdyu0")))))

(define device-map
  '(("gradus-root" (device . "/dev/vda2") (type . "ext4")
                   (uuid . "1454237d-7923-4816-827a-3064eba2b19d"))
    ("GRADUS-ESP" (device . "/dev/vda1") (type . "vfat")
                  (uuid . "34CB-A679"))))

(define file (string-append (or (getenv "TMPDIR") "/tmp")
                            "/gradus-serialized.scm"))
(serialize-to-file file answers device-map)
(define os (load file))

(test-assert "the generated file is a declaration"
  (operating-system? os))

(test-equal "the host name survives" "vm0"
  (operating-system-host-name os))

;; The two the answers declare plus the five %base-file-systems carries
;; (/dev/pts, /dev/shm, /sys/kernel/debug, efivars, /gnu/store) since #108.
(test-equal "all the file systems are present" 7
  (length (operating-system-file-systems os)))

(test-equal "the keyboard layout is rendered"
  "us"
  (keyboard-layout-name (operating-system-keyboard-layout os)))

(test-assert "NTP is rendered when the answers ask for it"
  (memq 'ntp (map (lambda (service)
                    (service-type-name (service-kind service)))
                  (operating-system-services os))))

(test-equal "one user is present" 1
  (length (operating-system-users os)))

(test-equal "an EFI bootloader targets the mounted ESP"
  '("/boot/efi")
  (bootloader-configuration-targets (operating-system-bootloader os)))

(test-equal "the account password survives serialization"
  "$6$abcdefgh$3rj1vTLX64btReFsM4MQ22otcD40l7vbtw7qCyr0dxc4kxNmgx53xVM8gWiLYbCqTHTbXFaVFU7ZT28pnvdyu0"
  (user-account-password (car (operating-system-users os))))

(test-assert "the groups the accounts refer to are declared"
  (let ((names (map user-group-name (operating-system-groups os))))
    (and (member "root" names) (member "wheel" names)
         (member "users" names)
         ;; %base-groups must survive, or system accounts lose theirs.
         (member "kvm" names))))

;; An encrypted root: the written file must carry the LUKS UUID form, not an
;; opaque `#<uuid ...>' object that Guix would refuse to read back.
(let* ((encrypted
        (append (assq-remove! (copy-tree answers) 'storage)
                '((storage (mode . simple) (disk . "/dev/vda")
                           (encryption (mode . luks) (name . "cryptroot"))))))
       (crypt-map
        (append (copy-tree device-map)
                '(("gradus-crypt" (device . "/dev/vda2")
                                  (type . "crypto_LUKS")
                                  (uuid . "0b5d5f7a-9d5e-4b7a-9a58-4f0c1c6b0d11")))))
       (crypt-file (string-append (or (getenv "TMPDIR") "/tmp")
                                  "/gradus-serialized-luks.scm")))
  (serialize-to-file crypt-file encrypted crypt-map)
  (define text (call-with-input-file crypt-file
                 (lambda (port)
                   (let loop ((chars '()))
                     (let ((c (read-char port)))
                       (if (eof-object? c)
                           (list->string (reverse chars))
                           (loop (cons c chars))))))))
  (define os (load crypt-file))

  (test-assert "the LUKS source is written as a readable uuid form"
    (string-contains text "(source (uuid \"0b5d5f7a-9d5e-4b7a-9a58-4f0c1c6b0d11\" 'luks))"))

  (test-assert "the reloaded declaration keeps the LUKS mapped device"
    (let ((mapped (operating-system-mapped-devices os)))
      (and (= 1 (length mapped))
           (eq? 'luks (uuid-type (mapped-device-source (car mapped))))
           (equal? '("cryptroot") (mapped-device-targets (car mapped)))))))

  ;; The LVM physical volume is a list of device names.  Written unquoted it
  ;; reads back as a procedure call and `guix system' refuses the whole
  ;; declaration — which is exactly how the LVM cell failed.
  (let* ((lvm-answers
          (append (assq-remove! (copy-tree answers) 'storage)
                  '((storage (mode . lvm) (disk . "/dev/vda")
                             (volume-group . "vg0")
                             (volumes ((name . "root") (type . "ext4")))))))
         (lvm-file (string-append (or (getenv "TMPDIR") "/tmp")
                                  "/gradus-serialized-lvm.scm")))
    (serialize-to-file lvm-file lvm-answers device-map)
    (define lvm-text (call-with-input-file lvm-file get-string-all))
    (define lvm-os (load lvm-file))

    (test-assert "the LVM volume group is the mapping's source"
      (string-contains lvm-text "(source \"vg0\")"))

    ;; The initrd opens only the mappings the boot file systems depend on, so
    ;; an LVM root without that dependency leaves the group inactive and the
    ;; machine stops in the initrd.
    (test-assert "the initrd is given the volume group to activate"
      (= 1 (length (operating-system-boot-mapped-devices lvm-os))))

    (test-assert "the reloaded declaration keeps the LVM mapped device"
      (let ((mapped (operating-system-mapped-devices lvm-os)))
        (and (= 1 (length mapped))
             (equal? "vg0" (mapped-device-source (car mapped)))
             (equal? '("vg0-root") (mapped-device-targets (car mapped)))))))

  (test-assert "the serializer refuses an encrypted declaration without a UUID"
    (not (false-if-exception
          (serialize-to-file
           (string-append (or (getenv "TMPDIR") "/tmp")
                          "/gradus-refused.scm")
           encrypted (copy-tree device-map)))))


(define serial-answers
  (acons 'boot '((bootloader . grub-efi) (timeout . 5)
                 (terminal-outputs console serial)
                 (terminal-inputs serial))
         answers))

(define serial-file (string-append (or (getenv "TMPDIR") "/tmp")
                                   "/gradus-serialized-serial.scm"))
(serialize-to-file serial-file serial-answers device-map)
(define serial-os (load serial-file))

(define (slurp file)
  (call-with-input-file file
    (lambda (port)
      (let loop ((chars '()))
        (let ((c (read-char port)))
          (if (eof-object? c)
              (list->string (reverse chars))
              (loop (cons c chars))))))))

(test-assert "the serial terminals reach the generated declaration"
  (string-contains (slurp serial-file)
                   "(terminal-outputs '(console serial))"))

(test-equal "the generated declaration speaks serial at 115200"
  '(0 115200)
  (let ((config (operating-system-bootloader serial-os)))
    (list (bootloader-configuration-serial-unit config)
          (bootloader-configuration-serial-speed config))))


  (test-equal "a headless declaration reports no environments"
    '()
    (let ((path (string-append (or (getenv "TMPDIR") "/tmp")
                               "/gradus-no-desktop.scm")))
      (serialize-to-file path answers device-map)
      (assq-ref (declaration-summary path) 'environments)))

  (test-equal "the declaration reports the environments it installs"
    '(gnome sway)
    (let ((path (string-append (or (getenv "TMPDIR") "/tmp")
                               "/gradus-desktop.scm")))
      (serialize-to-file path
                         (acons 'desktop '((environments . (gnome sway)))
                                answers)
                         device-map)
      (assq-ref (declaration-summary path) 'environments)))

;; The answer file is in a subdirectory, but its manifest is not.  Remove
;; the manifest after validation, before either renderer gets the answers.
(call-with-temporary-directory
 (lambda (directory)
   (define manifest "selection.scm")
   (define path (string-append directory "/config.scm"))
   (define versioned (string-append "hello@" (package-version hello) ":out"))
   (define expected (list "docker" "git" versioned "glibc:debug"))
   (define (requested-outputs os)
     (map (lambda (entry)
            (list (package-name (first entry)) (second entry)))
          (take (drop (operating-system-packages os) 2) 2)))
   (define selected
     (with-directory-excursion directory
       (mkdir "input")
       (call-with-output-file manifest
         (lambda (port)
           (write `(specifications->manifest (list ,versioned "glibc:debug")) port)))
       (call-with-output-file "input/answers.scm"
         (lambda (port)
           (write (acons 'software `((extra-packages "git") (manifest . ,manifest))
                         answers)
                  port)))
       (let* ((raw (read-answers "input/answers.scm"))
              (checked (validate-answers raw)))
         (test-equal "relative manifests use the installer's working directory"
           (cdr expected) (answer-package-names raw))
         (delete-file manifest)
         checked)))
   (let* ((software (assq-ref selected 'software))
          (grouped (acons 'software (acons 'package-groups '(docker) software)
                          (alist-delete 'software selected))))
     (test-equal "groups, extras and manifest retain their order"
       expected (answer-package-names grouped))
     (test-equal "the renderer selects the requested package outputs"
       '(("hello" "out") ("glibc" "debug"))
       (requested-outputs (render-answers grouped)))
     (serialize-to-file path grouped device-map)
     (test-equal "the declaration embeds the original specifications"
       expected (assq-ref (declaration-summary path) 'packages))
     (test-assert "the declaration does not refer to the manifest"
       (not (string-contains (slurp path) manifest)))
     (test-equal "the standalone declaration loads with the requested outputs"
       '(("hello" "out") ("glibc" "debug"))
       (requested-outputs (load path))))))

;; --- schema version 2 ------------------------------------------------

(define (with-pairs alist pairs)
  "PAIRS layered over ALIST, each new pair shadowing an earlier one."
  (if (null? pairs)
      alist
      (with-pairs (acons (caar pairs) (cdar pairs) alist) (cdr pairs))))

(define (generated sections)
  "The text of the declaration for the base answers with SECTIONS applied."
  (let ((path (string-append (or (getenv "TMPDIR") "/tmp")
                             "/gradus-serialized-v2.scm")))
    (serialize-to-file path (with-pairs answers sections) device-map)
    (slurp path)))

(define (generated-os sections device-map*)
  "The loaded declaration for the base answers with SECTIONS applied."
  (let ((path (string-append (or (getenv "TMPDIR") "/tmp")
                             "/gradus-serialized-v2-os.scm")))
    (serialize-to-file path (with-pairs answers sections) device-map*)
    (load path)))

(define v2-map
  (cons '("gradus-m1" (device . "/dev/vdb1") (type . "btrfs")
                     (uuid . "9b1f3d52-7a41-4c6e-9c02-1f5b8e0a7d33"))
        device-map))

(test-assert "static addressing reaches the generated declaration"
  (let ((text (generated '((network (management . static)
                                    (interface . "eno1")
                                    (address . "192.0.2.10/24")
                                    (gateway . "192.0.2.1")
                                    (name-servers . ("192.0.2.53")))))))
    (and (string-contains text "static-networking-service-type")
         (string-contains text "192.0.2.10/24")
         (string-contains text "192.0.2.53"))))

(test-assert "an NTP policy of off installs no time service"
  (not (string-contains (generated '((ntp (policy . off))))
                        "ntp-service-type")))

(test-assert "an NTP policy of once installs no time service"
  (not (string-contains (generated '((ntp (policy . once))))
                        "ntp-service-type")))

(test-assert "an NTP daemon carries the servers it was given"
  (let ((text (generated '((ntp (policy . daemon)
                                (servers . ("time.example.net")))))))
    (and (string-contains text "ntp-configuration")
         (string-contains text "time.example.net"))))

(test-assert "the default NTP policy installs the stock service"
  (let ((text (generated '((ntp (policy . daemon))))))
    (and (string-contains text "ntp-service-type")
         (not (string-contains text "ntp-configuration")))))

(test-assert "root SSH key-only is written as prohibit-password"
  (string-contains (generated '((root-ssh . key-only)
                                (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation")))
                   "(permit-root-login 'prohibit-password)"))

(test-assert "root SSH disabled is written as #f"
  (string-contains (generated '((root-ssh . disabled)))
                   "(permit-root-login #f)"))

(test-assert "root's key reaches root's authorized_keys"
  (let ((text (generated '((root-ssh . key-only)
                            (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation")))))
    (and (string-contains text "IGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT")
         (string-contains text "\"root\""))))

(test-assert "root mount flags reach the root file system"
  (let* ((os (generated-os
                 '((storage (mode . simple) (disk . "/dev/vda")
                            (options . "noatime")))
                 device-map))
         (root (find (lambda (fs)
                       (string=? (file-system-mount-point fs) "/"))
                     (operating-system-file-systems os))))
    ;; noatime is a mount flag, not an ext4 parameter: as an option the
    ;; kernel refuses it at boot, after the install looked complete.
    (and root
         (memq 'no-atime (file-system-flags root))
         (not (file-system-options root)))))

(define gnu-entry
  (list (cons 'device "/dev/vdb")
        (cons 'erase #t)
        (cons 'partitions
              (list (list (cons 'mount-point "/gnu")
                          (cons 'size 0)
                          (cons 'filesystem "btrfs")
                          (cons 'options "compress=zstd:3,noatime"))))))

(test-assert "a mount point on a second disk becomes a file system"
  (let* ((os (generated-os
               `((storage (mode . simple) (disk . "/dev/vda")
                          (mounts ,gnu-entry)))
               v2-map))
         (gnu (find (lambda (fs)
                      (string=? (file-system-mount-point fs) "/gnu"))
                    (operating-system-file-systems os))))
    (and gnu
         (string=? (file-system-options gnu) "compress=zstd:3")
         (memq 'no-atime (file-system-flags gnu))
         (string=? (file-system-type gnu) "btrfs"))))

(test-assert "the declaration points git and the daemon at the bundle"
  (let ((text (generated '((source (tls-certificates . ("ca.pem")))))))
    (and (string-contains text "SSL_CERT_FILE=/etc/gradus/ca-certificates.crt")
         (string-contains text "GIT_SSL_CAINFO=/etc/gradus/ca-certificates.crt"))))

(test-assert "the declaration without a certificate says nothing about one"
  (not (string-contains (generated '()) "SSL_CERT_FILE")))

;; The field takes a keyboard-layout record, not a string: a bare string
;; reads back as the layout the service cannot use (#104).
(test-assert "the keyboard layout is written as a record (#104)"
  (string-contains (generated '((desktop (environments . (gnome)))))
                   "(keyboard-layout (keyboard-layout \"us\"))"))

;; A desktop runs ntp through %desktop-services: a second service of the
;; type would provide it twice, so the servers become an override inside
;; modify-services (#105).
(test-assert "the desktop's ntp servers become an override, not a second service (#105)"
  (let ((text (generated '((desktop (environments . (gnome)))
                           (ntp (policy . daemon)
                                (servers . ("time.example.net")))))))
    (and (string-contains text "(ntp-service-type config =>")
         (string-contains text "time.example.net")
         (not (string-contains text "(service ntp-service-type")))))

;; A configuration's servers are `ntp-server' records, so what the reload
;; reads back is their addresses (#105).
(define (ntp-server-addresses service)
  (map ntp-server-address
       (ntp-configuration-servers (service-value service))))

(test-assert "the reloaded desktop declaration carries one ntp override (#105)"
  (let* ((os (generated-os '((desktop (environments . (gnome)))
                             (ntp (policy . daemon)
                                  (servers . ("time.example.net"))))
                          device-map))
         (ntps (filter (lambda (service)
                         (eq? ntp-service-type (service-kind service)))
                       (operating-system-services os))))
    (and (= 1 (length ntps))
         (equal? '("time.example.net")
                 (ntp-server-addresses (car ntps))))))

;; A policy of `off' or `once' leaves the desktop base list without its ntp
;; daemon: the written declaration filters the service out itself, and the
;; override clause goes with it, for there is no service left to modify.
(test-assert "the desktop base list is filtered when the ntp policy is off"
  (let ((text (generated '((desktop (environments . (gnome)))
                           (ntp (policy . off))))))
    (and (string-contains text "(filter (lambda (service)")
         (not (string-contains text "(service ntp-service-type"))
         (not (string-contains text "(ntp-service-type config =>")))))

(test-assert "the reloaded desktop declaration with the policy off runs no ntp service"
  (let* ((os (generated-os '((desktop (environments . (gnome)))
                             (ntp (policy . off)))
                           device-map))
         (ntps (filter (lambda (service)
                         (eq? ntp-service-type (service-kind service)))
                       (operating-system-services os))))
    (null? ntps)))

(test-assert "the reloaded desktop declaration with the policy once runs no ntp service"
  (let* ((os (generated-os '((desktop (environments . (gnome)))
                             (ntp (policy . once)))
                           device-map))
         (ntps (filter (lambda (service)
                         (eq? ntp-service-type (service-kind service)))
                       (operating-system-services os))))
    (null? ntps)))

;; The daemon policy keeps the base list untouched: no filter, and with no
;; servers named, no override clause either.
(test-assert "the desktop base list is unfiltered when the ntp policy is daemon"
  (let ((text (generated '((desktop (environments . (gnome)))
                           (ntp (policy . daemon))))))
    (and (not (string-contains text "(filter (lambda (service)"))
         (string-contains text "(modify-services %desktop-services")
         (not (string-contains text "(ntp-service-type config =>")))))

;; Servers named under a policy of off go where the daemon goes: nowhere.
;; A server behind the operator's back would be a setting nobody chose.
(test-assert "servers named under a policy of off reach no declaration"
  (let ((text (generated '((desktop (environments . (gnome)))
                           (ntp (policy . off)
                                (servers . ("time.example.net")))))))
    (and (not (string-contains text "(ntp-service-type config =>"))
         (not (string-contains text "time.example.net")))))

;; %base-services provides no ntp, so the plain service stays and carries
;; the servers (#105).
(test-assert "a headless declaration keeps its plain ntp service (#105)"
  (let ((text (generated '((ntp (policy . daemon)
                                (servers . ("time.example.net")))))))
    (and (string-contains text "(service ntp-service-type")
         (string-contains text "(ntp-server (address \"time.example.net\"))")
         (not (string-contains text "(ntp-service-type config =>")))))



(define (load-efi-config update?)
  (let ((boot `((bootloader . grub-efi) (default-entry . 3)
                (timeout . 5) (stop-at-menu . #t) (update-nvram . ,update?))))
    (serialize-to-file file (acons 'boot boot (alist-delete 'boot answers))
                       device-map)
    (operating-system-bootloader (load file))))

(let ((config (load-efi-config #f)))
  (test-equal "the stop flag overrides the countdown after reload" -1
    (bootloader-configuration-timeout config))
  (test-equal "the default entry survives serialisation" 3
    (bootloader-configuration-default-entry config))
  (test-eq "the declaration uses removable EFI without NVRAM updates"
    grub-efi-removable-bootloader
    (bootloader-configuration-bootloader config)))
(test-eq "the declaration uses ordinary EFI with NVRAM updates"
  grub-efi-bootloader
  (bootloader-configuration-bootloader (load-efi-config #t)))

;; --- bootloader none ----------------------------------------------------

;; `none' is a deliberate answer: the existing bootloader is left untouched.
;; The field cannot be omitted — `bootloader' has no default in the
;; operating-system record, so a declaration without it does not load — and
;; `#f' is the record's way of saying "install nothing"
;; (docs/contract.md, bootloader).
(define none-answers
  (map (lambda (entry)
         (if (eq? (car entry) 'boot)
             (cons 'boot '((bootloader . none) (timeout . 5)))
             entry))
       answers))

(define none-text (serialize-answers none-answers device-map))

(test-assert "bootloader none serialises as (bootloader #f) with no configuration"
  (and (string-contains none-text "(bootloader #f)")
       (not (string-contains none-text "bootloader-configuration"))))

(define none-file (string-append (or (getenv "TMPDIR") "/tmp")
                                 "/gradus-serialized-none.scm"))
(call-with-output-file none-file
  (lambda (port) (display none-text port)))
(define none-os (load none-file))

;; The round trip: what was written is a declaration this installer could
;; install, and it installs no bootloader.
(test-assert "the no-bootloader declaration loads and installs no bootloader"
  (and (operating-system? none-os)
       (not (operating-system-bootloader none-os))))

;; --- the kernel the answers name -----------------------------------------

(test-assert "the kernel the answers name is emitted"
  (string-contains
   (serialize-answers
    (acons 'boot '((bootloader . grub-efi) (timeout . 5)
                   (kernel . linux-libre))
           answers)
    device-map)
   "(kernel linux-libre)"))

(test-assert "an unnamed kernel is emitted as linux-libre"
  (string-contains (call-with-input-file file get-string-all)
                   "(kernel linux-libre)"))

;; --- secrets never reach the declaration (C2-2) ---------------------------

;; The passphrase and the EAP password are answer values the live installer
;; uses.  `serialize' writes what `guix system init' installs, which lives in
;; the store and is world-readable: a secret there would be readable by every
;; user on the target for the life of the generation.
(define wireless-answers
  (acons 'network
         '((management . dhcp) (kind . wireless) (interface . "wlp1s0")
           (security . wpa-psk) (ssid . "ExampleNet")
           (passphrase . "correct horse battery staple"))
         (alist-delete 'network
                       (acons 'profile "desktop" answers))))

(test-assert "a wireless passphrase never appears in the declaration"
  (let ((text (serialize-answers wireless-answers device-map)))
    (and (not (string-contains text "correct horse battery staple"))
         (not (string-contains text "passphrase"))
         (not (string-contains text "wpa-psk")))))

(define eap-answers
  (acons 'network
         '((management . dhcp) (kind . wireless) (interface . "wlp1s0")
           (security . wpa-eap) (ssid . "CorpWifi")
           (eap (eap-method . PEAP) (identity . "alice")
                (password . "s3cret") (ca-certificate . #f)))
         (alist-delete 'network
                       (acons 'profile "desktop" answers))))

(test-assert "an EAP password never appears in the declaration"
  (let ((text (serialize-answers eap-answers device-map)))
    ;; `password' is a legitimate field name in the declaration (the account
    ;; hashes); what must never appear is the secret the answer carried.
    (not (string-contains text "s3cret"))))

;; The file must say everything the rendered record says about its file
;; systems, because the two are read by different programs: the review reads
;; the record, `guix system init' reads the file.  A field the writer drops
;; falls back to the record's default, and those defaults are not neutral --
;; efivarfs on a BIOS machine cannot mount at all, and only `mount-may-fail?
;; #t' keeps that from stopping the boot at four seconds with no message
;; naming the cause.
(test-assert "the declaration keeps the fields a file system was given"
  (let ((text (serialize-answers answers device-map)))
    (and (string-contains text "(mount-may-fail? #t)")
         (string-contains text "(check? #f)")
         (string-contains text "(create-mount-point? #t)"))))

(test-assert "a file system with default fields stays quiet"
  (let* ((text (serialize-answers answers device-map))
         (start (string-contains text "(mount-point \"/\")"))
         (end (string-contains text "(mount-point" (+ start 1)))
         (root (substring text start end)))
    ;; The root file system is written with the defaults left out: a
    ;; declaration that spells out `(check? #t)' for every entry buries what
    ;; the operator actually chose.
    (not (string-contains root "mount-may-fail?"))))

;; A partition carrying the gnu-directory mark earns two more file systems,
;; and the written declaration has to carry them: the review reads the record,
;; `guix system init' reads this file.  The order is the part that makes the
;; machine boot, so it is asserted here rather than left to the record.
(define marked-answers
  '((schema-version . 2)
    (profile . "headless")
    (host-name . "vm0")
    (timezone . "UTC")
    (keyboard . "us")
    (ntp . #t)
    (locale . "en_US.utf8")
    (storage (mode . simple) (disk . "/dev/vda") (table-type . gpt)
             (filesystem . "ext4")
             (mounts
              ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
               (partitions
                ((mount-point . "/data") (filesystem . "btrfs")
                 (gnu-directory . #t))))))
    (boot (bootloader . grub-bios) (timeout . 5))
    (users ((name . "tester") (group . "users")))))

(test-assert "the gnu-directory mark reaches the declaration"
  (let* ((text (serialize-answers marked-answers device-map))
         (data (string-contains text "(mount-point \"/data\")"))
         (gnu (string-contains text "(mount-point \"/gnu\")"))
         (bind (string-contains text "/root/data/gnu")))
    (and data gnu bind (< data gnu) (< gnu bind))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
