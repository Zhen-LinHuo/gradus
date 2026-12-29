;;; tests/render.scm — answers-to-declaration rendering tests.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (srfi srfi-1)
             (guix packages)
             (gnu system)
             (gnu system file-systems)
             (gnu system mapped-devices)
             (gnu system uuid)
             (gnu system shadow)
             (gnu bootloader)
             (gnu bootloader grub)
             (gnu services)
             (gnu services base)
             (gnu services desktop)
             (gnu services networking)
             (gradus render)
             (gradus config)
             (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)


  (define answers
    '((schema-version . 1)
      (profile . "headless")
      (host-name . "vm0")
      (timezone . "UTC")
      (locale . "en_US.utf8")
      (storage (mode . simple) (disk . "/dev/vda"))
      (boot (bootloader . grub-efi) (timeout . 3))
      (users ((name . "tester") (group . "users")))))

  (define (with-key key value)
    (append (assq-remove! (copy-tree answers) key)
            (list (cons key value))))

  (define os (render-answers answers))

  (test-assert "the result is an operating-system"
    (operating-system? os))

  (test-equal "the host name comes from the answers"
    "vm0"
    (operating-system-host-name os))

  (test-equal "the account named in the answers is rendered, plus root"
    2
    (length (operating-system-users os)))

  (define (boot-config boot)
    (operating-system-bootloader (render-answers (with-key 'boot boot))))

  (test-equal "a false stop flag preserves immediate boot" 0
    (bootloader-configuration-timeout
     (boot-config '((bootloader . grub-efi) (timeout . 0) (stop-at-menu . #f)))))
  (test-equal "the first menu entry is the default" 0
    (bootloader-configuration-default-entry (operating-system-bootloader os)))
  (test-equal "the requested default entry reaches GRUB" 3
    (bootloader-configuration-default-entry
     (boot-config '((bootloader . grub-efi) (default-entry . 3)))))
  (test-eq "EFI updates NVRAM by default" grub-efi-bootloader
    (bootloader-configuration-bootloader (operating-system-bootloader os)))
  (test-eq "EFI with NVRAM updates enabled uses ordinary GRUB" grub-efi-bootloader
    (bootloader-configuration-bootloader
     (boot-config '((bootloader . grub-efi) (update-nvram . #t)))))
  (test-eq "EFI without NVRAM updates uses the removable loader"
    grub-efi-removable-bootloader
    (bootloader-configuration-bootloader
     (boot-config '((bootloader . grub-efi) (update-nvram . #f)))))
  (test-eq "BIOS ignores the NVRAM choice" grub-bootloader
    (bootloader-configuration-bootloader
     (boot-config '((bootloader . grub-bios) (update-nvram . #f)))))

  (test-equal "a BIOS bootloader refuses a mount point and uses the disk"
    '("/dev/vdb")
    (bootloader-configuration-targets
     (operating-system-bootloader
      (render-answers
       (list (cons 'schema-version 1)
             (cons 'profile "headless")
             (cons 'storage (storage-answers 'simple "/dev/vdb"))
             (cons 'boot '((bootloader . grub-bios) (target . "/boot/efi")))
             (cons 'users '(((name . "t") (group . "users")))))))))

  (test-assert "root is always present"
    (any (lambda (u) (equal? (user-account-name u) "root"))
         (operating-system-users os)))

  (test-assert "a user password reaches the account"
    (let* ((answers (with-key 'users
                              '(((name . "tester") (group . "users")
                                 (password . "$6$salt$hash")))))
           (users (operating-system-users (render-answers answers))))
      (any (lambda (u) (equal? (user-account-password u) "$6$salt$hash")) users)))

  ;; The devices a desktop talks to answer to these groups, and a user
  ;; without them cannot use audio, a camera or a plugged-in input device (#109).
  (test-assert "a desktop user joins the device groups (#109)"
    (let* ((desktop (with-key 'desktop '((environments . (gnome)))))
           (account (find (lambda (u) (equal? "tester" (user-account-name u)))
                          (operating-system-users (render-answers desktop))))
           (groups (user-account-supplementary-groups account)))
      (and (member "wheel" groups)
           (member "input" groups)
           (member "audio" groups)
           (member "video" groups)
           (= (length groups) (length (delete-duplicates groups))))))

  (test-equal "a headless user keeps the groups the answers name (#109)"
    '("wheel" "docker")
    (user-account-supplementary-groups
     (find (lambda (u) (equal? "tester" (user-account-name u)))
           (operating-system-users
            (render-answers
             (with-key 'users
                       '(((name . "tester") (group . "users")
                          (groups "wheel" "docker")))))))))

  ;; %base-file-systems is appended beside the answers' own file systems
  ;; (#108), so the label check reads only what the answers declared.
  (test-equal "the file systems the answers declare are addressed by label"
    '("gradus-root" "GRADUS-ESP")
    (map (lambda (fs)
           (file-system-device->string (file-system-device fs)))
         (filter (lambda (fs)
                   (member (file-system-mount-point fs) '("/" "/boot/efi")))
                 (operating-system-file-systems os))))

  ;; A declaration without them loses the pseudo file systems every Linux
  ;; system needs (#108).
  (test-assert "the base file systems are declared (#108)"
    (let ((points (map file-system-mount-point
                       (operating-system-file-systems os))))
      (and (member "/dev/pts" points)
           (member "/dev/shm" points)
           (member "/sys/kernel/debug" points))))

    ;; %base-services gives every tty %default-console-font, which across
    ;; Guix's Unifont-APL8x16 subset carries no Cyrillic at all: a machine
    ;; installed for Russian boots to tofu on tty1.  The official installer
    ;; names LatGrkCyr-8x16 for those locales (gnu/installer/services.scm), and
    ;; so does this one.
    (test-equal "a Russian locale gets a console font with Cyrillic"
      "LatGrkCyr-8x16" (console-font-for '((locale . "ru_RU.utf8"))))
    (test-equal "a Greek locale gets the same font"
      "LatGrkCyr-8x16" (console-font-for '((locale . "el_GR.utf8"))))
    (test-equal "a Ukrainian locale gets it too"
      "LatGrkCyr-8x16" (console-font-for '((locale . "uk_UA.utf8"))))
    (test-assert "a Latin locale keeps the default console font"
      (not (console-font-for '((locale . "en_US.utf8")))))
    (test-assert "a CJK locale keeps it as well"
      (not (console-font-for '((locale . "zh_CN.utf8")))))

    (test-assert "the rendered services carry the locale's console font"
      (let ((services (operating-system-services
                       (render-answers (with-key 'locale "ru_RU.utf8")))))
        (any (lambda (entry)
               (and (eq? (service-kind entry) console-font-service-type)
                    (every (lambda (pair)
                             (equal? (cdr pair) "LatGrkCyr-8x16"))
                           (service-value entry))))
             services)))

    (test-assert "and a Latin locale still renders exactly one font per tty"
      (let ((fonts (filter (lambda (entry)
                             (eq? (service-kind entry) console-font-service-type))
                           (operating-system-services os))))
        (and (= 1 (length fonts))
             (= 6 (length (service-value (car fonts)))))))

  ;; The mount plan has to carry the flags, because a flag decides HOW to
  ;; mount: %base-file-systems carries /gnu/store as a bind of the live store,
  ;; and `mount -t none /gnu/store …' would ask for a driver called none.
  (test-assert "the mount plan keeps the bind flag of /gnu/store"
    (let* ((plan (configuration-plan os))
           (fs (find (lambda (entry)
                       (string=? "/gnu/store" (assq-ref entry 'mount-point)))
                     (assq-ref plan 'file-systems))))
      (and fs (memq 'bind-mount (assq-ref fs 'flags)))))

  ;; A data volume may legitimately declare /gnu/store itself; the bind mount
  ;; from %base-file-systems then stays out (#108).
  (test-assert "a base file system the answers declare is not added twice (#108)"
    (let* ((with-store
            (with-key 'storage
                      '((mode . simple) (disk . "/dev/vda")
                        (data-volumes ((mount-point . "/gnu/store")
                                       (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                                       (type . "ext4"))))))
           (gnu (filter (lambda (fs)
                          (string=? "/gnu/store"
                                    (file-system-mount-point fs)))
                        (operating-system-file-systems
                         (render-answers with-store)))))
      (and (= 1 (length gnu))
           (uuid? (file-system-device (car gnu))))))

  (test-begin "assembled storage")

  (define nas-answers
    (append answers
            '((assemble ((kind . lvm)
                         (source . "/dev/mapper/cryptdata")
                         (target . "/dev/mapper/vg0"))))))

  (test-equal "an assemble entry becomes a mapped device"
    1
    (length (operating-system-mapped-devices (render-answers nas-answers))))

  (test-equal "the mapped device keeps its source"
    "/dev/mapper/cryptdata"
    (mapped-device-source
     (car (operating-system-mapped-devices (render-answers nas-answers)))))

  (test-assert "mdadm assembly is refused until implemented"
    (catch #t
      (lambda ()
        (render-answers
         (append answers
                 '((assemble ((kind . md)
                              (source . "/dev/disk/by-id/wwn-x")
                              (target . "/dev/md0"))))))
        #f)
      (lambda args #t)))

  (test-assert "a data volume is adopted by its file-system UUID"
    (let* ((nas (with-key 'storage
                          '((mode . simple)
                            (disk . "/dev/vda")
                            (data-volumes ((mount-point . "/srv/data")
                                           (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                                           (type . "ext4"))))))
           (volumes (filter (lambda (fs)
                              (string=? "/srv/data"
                                        (file-system-mount-point fs)))
                            (operating-system-file-systems
                             (render-answers nas)))))
      (and (= 1 (length volumes))
           (uuid? (file-system-device (car volumes))))))

  (test-assert "an encrypted root is declared by its LUKS UUID"
    (let* ((answers (with-key 'storage
                              '((mode . simple) (disk . "/dev/vda")
                                (encryption (mode . luks) (name . "cryptroot")))))
           (device-map '(("GRADUS-ESP" (device . "/dev/vda1") (type . "vfat")
                          (uuid . "34CB-A679"))
                         ("gradus-root" (device . "/dev/mapper/cryptroot")
                          (type . "ext4")
                          (uuid . "1454237d-7923-4816-827a-3064eba2b19d"))
                         ("gradus-crypt" (device . "/dev/vda2")
                          (type . "crypto_LUKS")
                          (uuid . "0b5d5f7a-9d5e-4b7a-9a58-4f0c1c6b0d11"))))
           (mapped (operating-system-mapped-devices
                    (render-answers/devices answers device-map)))
           (root (find (lambda (md) (eq? luks-device-mapping
                                         (mapped-device-type md)))
                       mapped)))
      (and root
           (uuid? (mapped-device-source root))
           (eq? 'luks (uuid-type (mapped-device-source root)))
           (equal? '("cryptroot") (mapped-device-targets root))
           (equal? "/dev/vda2"
                   (assq-ref (assoc-ref device-map "gradus-crypt") 'device)))))

  (test-assert "no mapped device is declared when the LUKS UUID is unknown"
    (let* ((answers (with-key 'storage
                              '((mode . simple) (disk . "/dev/vda")
                                (encryption (mode . luks)))))
           (device-map '(("gradus-crypt" (device . "/dev/vda2")
                          (type . "crypto_LUKS"))))
           (mapped (operating-system-mapped-devices
                    (render-answers/devices answers device-map))))
      ;; A path-sourced LUKS device would produce a declaration GRUB cannot
      ;; unlock, so nothing is declared and the serializer refuses to write it.
      (null? mapped)))

  (test-assert "swap is declared without extra dependencies"
    (let* ((answers (with-key 'storage
                              '((mode . simple) (disk . "/dev/vda")
                                (swap-size . 1024))))
           (swap (car (operating-system-swap-devices
                       (render-answers/devices answers '())))))
      (null? (swap-space-dependencies swap))))

  (test-end "assembled storage")

  (test-begin "sources and proxy")

  (define sourced
    (append (copy-tree answers)
            '((proxy (http . "http://proxy.example.net:3128")
                     (https . "http://proxy.example.net:3128")
                     (no-proxy . ("cache.example.net")))
              (source (substitute-services
                       ((name . "lan-cache")
                        (url . "http://cache.example.net")
                        (kind . builder)))))))

  (define guix-conf
    (service-value
     (find (lambda (service) (eq? (service-kind service) guix-service-type))
           (operating-system-services (render-answers sourced)))))

  (test-equal "the substitute URL reaches the guix service"
    '("http://cache.example.net")
    (guix-configuration-substitute-urls guix-conf))

  (test-assert "the proxy reaches the daemon environment"
    (let ((env (guix-configuration-environment guix-conf)))
      (and (member "http_proxy=http://proxy.example.net:3128" env)
           (member "no_proxy=cache.example.net" env))))

  (test-end "sources and proxy")

  (test-begin "software groups")

  (define grouped
    (with-key 'software '((package-groups . (console)))))

  (test-assert "a selected group's packages reach the operating system"
    (let* ((os (render-answers/devices grouped '()))
           (names (map (lambda (package) (package-name package))
                       (operating-system-packages os))))
      (and (member "tmux" names)
           (member "w3m" names))))

  (test-end "software groups")

  ;; Guix's shape for LVM is its own: the volume group's name is the source and
  ;; `VG-LV' is the target.  A device as source leaves the group unactivated in
  ;; the initrd, and the machine stops there.
  (test-assert "an lvm target names its volume group as the mapping's source"
    (let* ((os (render-answers
                (with-key 'storage '((mode . lvm) (disk . "/dev/vda")
                                     (volume-group . "vg0")
                                     (volumes ((name . "root")
                                               (size . "100%FREE")))))))
           (devices (operating-system-mapped-devices os)))
      (and (= 1 (length devices))
           (equal? "vg0" (mapped-device-source (car devices)))
           (equal? '("vg0-root") (mapped-device-targets (car devices))))))

  (test-assert "the lvm root depends on the mapping it lives on"
    (let ((root (car (operating-system-file-systems
                      (render-answers
                       (with-key 'storage '((mode . lvm) (disk . "/dev/vda")
                                            (volume-group . "vg0")
                                            (volumes ((name . "root")
                                                      (size . "100%FREE"))))))))))
      (and (equal? "/" (file-system-mount-point root))
           (= 1 (length (file-system-dependencies root))))))

  ;; The base file systems (#108) sit beside the answers' own, so the
  ;; comparison is against what the answers declared.
  (define (declared-mount-points os)
    (lset-difference
     equal?
     (map file-system-mount-point (operating-system-file-systems os))
     (map file-system-mount-point %base-file-systems)))

  (test-equal "an EFI lvm target keeps an ESP beside the root"
    '("/" "/boot/efi")
    (declared-mount-points
     (render-answers
      (with-key 'storage '((mode . lvm) (disk . "/dev/vda")
                           (volume-group . "vg0")
                           (volumes ((name . "root")
                                     (size . "100%FREE"))))))))

  (test-equal "a BIOS lvm target declares no ESP"
    '("/")
    (let* ((with-storage
            (with-key 'storage '((mode . lvm) (disk . "/dev/vda")
                                 (volume-group . "vg0")
                                 (volumes ((name . "root")
                                           (size . "100%FREE"))))))
           (bios (acons 'boot '((bootloader . grub-bios))
                        (assq-remove! (copy-tree with-storage) 'boot))))
      (declared-mount-points (render-answers bios))))

  (test-assert "storage modes other than simple and lvm are refused"
    (catch #t
      (lambda ()
        (render-answers (with-key 'storage
                                 '((mode . raid) (disk . "/dev/vda"))))
        #f)
      (lambda args #t)))

  ;; `none' is a real answer, not a refusal: the system is written and nothing
  ;; is installed to start it, which is what an operator who keeps an existing
  ;; bootloader asked for (docs/testing.md, T8).
  (test-assert "bootloader `none' yields a system with no bootloader"
    (not (operating-system-bootloader
          (render-answers (with-key 'boot '((bootloader . none)))))))



  (test-equal "a serial console survives into the bootloader record"
    '((console serial) (serial) 0 115200)
    (let ((config (operating-system-bootloader
                   (render-answers
                    (with-key 'boot
                              '((bootloader . grub-efi) (timeout . 5)
                                (terminal-outputs console serial)
                                (terminal-inputs serial)))))))
      (list (bootloader-configuration-terminal-outputs config)
            (bootloader-configuration-terminal-inputs config)
            (bootloader-configuration-serial-unit config)
            (bootloader-configuration-serial-speed config))))


  (test-assert "a desktop environment renders its services and packages"
    (let* ((os (render-answers
                (with-key 'desktop '((environments . (gnome sway))))))
           (kinds (map service-kind (operating-system-services os)))
           (names (map package-name (operating-system-packages os))))
      (and (memq gnome-desktop-service-type kinds)
           (not (memq dhcpcd-service-type kinds))
           (member "font-google-noto" names)
           (member "sway" names)
           (not (member "icewm" names)))))

  (test-assert "headless keeps its network manager and gains no desktop"
    (let* ((os (render-answers answers))
           (kinds (map service-kind (operating-system-services os)))
           (names (map package-name (operating-system-packages os))))
      (and (memq dhcpcd-service-type kinds)
           (not (memq gnome-desktop-service-type kinds))
           (not (member "font-google-noto" names)))))

  ;; %desktop-services already runs ntp; providing it again is providing the
  ;; service twice (#105).  The answers' servers become an override on the
  ;; service the desktop brings.
;; A configuration's servers are `ntp-server' records, so what a test reads
;; back is their addresses (#105).
(define (ntp-server-addresses service)
  (map ntp-server-address
       (ntp-configuration-servers (service-value service))))

  (test-assert "a desktop does not provide ntp twice (#105)"
    (let* ((desktop (append answers
                            '((desktop (environments . (gnome)))
                              (ntp (policy . daemon)
                                   (servers . ("time.example.net"))))))
           (services (operating-system-services (render-answers desktop)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (and (= 1 (length ntps))
           (equal? '("time.example.net")
                   (ntp-server-addresses (car ntps))))))

  (test-assert "a desktop without servers keeps the stock ntp (#105)"
    (let* ((desktop (append answers
                            '((desktop (environments . (gnome))))))
           (services (operating-system-services (render-answers desktop)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (= 1 (length ntps))))

  ;; %base-services provides no ntp, so the plain service is the only one and
  ;; it carries the answers' servers (#105).
  (test-assert "a headless target keeps its plain ntp service with servers (#105)"
    (let* ((answers (append answers
                            '((ntp (policy . daemon)
                                   (servers . ("time.example.net"))))))
           (services (operating-system-services (render-answers answers)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (and (= 1 (length ntps))
           (equal? '("time.example.net")
                   (ntp-server-addresses (car ntps))))))

  ;; A policy of `off' or `once' means no daemon, on a desktop too: the
  ;; service %desktop-services provides unconditionally leaves the list,
  ;; because an override cannot express "none".
  (test-assert "a desktop with the ntp policy off provides no ntp service"
    (let* ((desktop (append answers
                            '((desktop (environments . (gnome)))
                              (ntp (policy . off)))))
           (services (operating-system-services (render-answers desktop)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (null? ntps)))

  (test-assert "a desktop with the ntp policy once provides no ntp service"
    (let* ((desktop (append answers
                            '((desktop (environments . (gnome)))
                              (ntp (policy . once)))))
           (services (operating-system-services (render-answers desktop)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (null? ntps)))

  ;; The daemon policy keeps the base service: only off and once filter it.
  (test-assert "a desktop with the ntp policy daemon keeps the stock service"
    (let* ((desktop (append answers
                            '((desktop (environments . (gnome)))
                              (ntp (policy . daemon)))))
           (services (operating-system-services (render-answers desktop)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (= 1 (length ntps))))

  ;; The headless paths are unchanged: no daemon was ever installed for
  ;; these policies, and none is now.
  (test-assert "a headless target with the ntp policy off installs no service"
    (let* ((headless (append answers '((ntp (policy . off)))))
           (services (operating-system-services (render-answers headless)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (null? ntps)))

  (test-assert "a headless target with the ntp policy once installs no service"
    (let* ((headless (append answers '((ntp (policy . once)))))
           (services (operating-system-services (render-answers headless)))
           (ntps (filter (lambda (s)
                           (eq? ntp-service-type (service-kind s)))
                         services)))
      (null? ntps)))

  ;; A marked volume derives the whole arrangement, and the order is what
  ;; makes it boot: the volume at its own mount point first, so the bind's
  ;; source exists when the initrd runs; the device at /gnu next, so the
  ;; bootloader's `search' finds a non-bind mount the store lives under; the
  ;; bind last, covering it with the directory the store actually lives in.
  ;; Two ways that order has already been got wrong on a real machine: a boot
  ;; that dies in GRUB with "initrd.img: not found", and a system whose PAM
  ;; and D-Bus die at boot because the store's links were written through the
  ;; view that was later covered.
  (define (marked-answers mount-point)
    (with-key 'storage
              `((mode . simple) (disk . "/dev/vda")
                (data-volumes ((device . "label:DATA")
                               (mount-point . ,mount-point)
                               (type . "ext4")
                               (gnu-directory . #t))))))

  (define (marked-file-systems mount-point)
    (operating-system-file-systems
     (render-answers (marked-answers mount-point))))

  (define (at point file-systems)
    (filter (lambda (fs) (string=? (file-system-mount-point fs) point))
            file-systems))

  (test-assert "a marked volume keeps one mount of its own and two of /gnu"
    ;; One, not two: the normal data-volume path must not also emit the
    ;; marked entry, or /gnu is declared twice and the second wins by list
    ;; order without saying so.
    (let ((fs (marked-file-systems "/data")))
      (and (= 1 (length (at "/data" fs)))
           (= 2 (length (at "/gnu" fs))))))

  (test-assert "the plain mount of /gnu comes before the bind that covers it"
    (let ((gnu (at "/gnu" (marked-file-systems "/data"))))
      (and (= 2 (length gnu))
           (null? (file-system-flags (car gnu)))
           (memq 'bind-mount (file-system-flags (cadr gnu))))))

  (test-assert "the bind's source is spelled the way the initrd sees it"
    ;; Guix prefixes a bind's target with the initrd root and never its source
    ;; (gnu/build/file-systems.scm), so a source of /data/gnu is a path the
    ;; initrd does not have and the boot dies at statfs-raw.  /root/data/gnu
    ;; is that same directory as the initrd sees it.
    (let ((bind (find (lambda (fs)
                        (memq 'bind-mount (file-system-flags fs)))
                      (at "/gnu" (marked-file-systems "/data")))))
      (and bind
           (equal? "/root/data/gnu" (file-system-device bind)))))

  (test-assert "all three are boot file systems, in the order that boots"
    (let* ((fs (marked-file-systems "/data"))
           (mine (filter (lambda (f)
                           (member (file-system-mount-point f)
                                   '("/data" "/gnu")))
                         fs)))
      (and (every file-system-needed-for-boot? mine)
           (equal? '("/data" "/gnu" "/gnu")
                   (map file-system-mount-point mine)))))

  (test-assert "the bind carries no dependency clause"
    ;; Ordering it with (dependencies (list ...)) hung a real machine: the
    ;; requirement was one shepherd never satisfied at boot, so the file
    ;; system stayed deferred forever and took user-processes, elogind and
    ;; sshd down with it.  needed-for-boot? is what orders it instead.
    (let ((bind (find (lambda (fs)
                        (memq 'bind-mount (file-system-flags fs)))
                      (at "/gnu" (marked-file-systems "/data")))))
      (and bind (null? (file-system-dependencies bind)))))

  (test-assert "a marked partition derives the same three"
    ;; The mark sits on a partition of an additional disk as readily as on an
    ;; adopted volume; the arrangement does not depend on which.
    (let ((fs (operating-system-file-systems
               (render-answers
                (with-key 'storage
                          '((mode . simple) (disk . "/dev/vda")
                            (mounts ((device . "/dev/vdb") (erase . #t)
                                     (table-type . gpt)
                                     (partitions ((mount-point . "/srv")
                                                  (size . 0)
                                                  (filesystem . "ext4")
                                                  (gnu-directory . #t)))))))))))
      (and (= 1 (length (at "/srv" fs)))
           (= 2 (length (at "/gnu" fs)))
           (find (lambda (f) (memq 'bind-mount (file-system-flags f)))
                 (at "/gnu" fs)))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
