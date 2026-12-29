;;; gradus/render.scm — answers to an operating-system declaration.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus render)
  #:use-module (gradus fs)
  #:use-module (gradus package-groups)
  #:use-module (gradus selection)
  #:use-module (gnu)
  #:use-module (gnu bootloader)
  #:use-module (gnu bootloader grub)
  #:use-module (gnu packages linux)
  #:use-module (gnu system)
  #:use-module (gnu system shadow)
  #:use-module (gnu packages)
  #:use-module (gnu system keyboard)
  #:use-module (gnu system mapped-devices)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system linux-initrd)
  #:use-module (gnu system uuid)
  #:use-module (gnu services)
  #:use-module (gnu services base)
  #:use-module (gnu services desktop)
  #:use-module (gnu services ssh)
  #:use-module (gnu services xorg)
  #:use-module (guix gexp)
  #:use-module (gnu services networking)
  #:use-module (ice-9 string-fun)
  #:use-module (srfi srfi-13)
  #:use-module (gradus answers)
  #:use-module (gradus storage)
  #:use-module (srfi srfi-1)
  #:export (%root-label
            %esp-label
            render-answers
            render-answers/devices
            console-font-for
            with-console-font
            mount-flags mount-options
            root-ssh-permit
            certificate-environment
            answer-authorized-keys
            answer-package-names
            answer-desktop-package-names
            answer-kernel
            answer-kernel-symbol
            boot-initrd-modules
            boot-initrd-extras
            answer-environments
            ntp-policy
            desktop-environment?
            environment-needs-x?
            answers-need-x?
            crypt-container-known?
            proxy-environment))

;;; The labels are the contract between the storage step, which creates them
;;; on the target, and the declaration, which mounts by label.  They are
;;; defined once, here.

(define %root-label "gradus-root")
(define %esp-label "GRADUS-ESP")

(define (encryption answers)
  "The encryption section of the answers, or #f."
  (assq-ref (assq-ref answers 'storage) 'encryption))

(define (crypt-name answers)
  (or (assq-ref (encryption answers) 'name) "cryptroot"))

(define (swap-size answers)
  (or (assq-ref (assq-ref answers 'storage) 'swap-size) 0))

(define (answer-kernel-symbol answers)
  "The kernel the answers name, as the symbol the declaration writes.  The
default is linux-libre (docs/contract.md, boot.kernel)."
  (or (assq-ref (assq-ref answers 'boot) 'kernel) 'linux-libre))

(define (answer-kernel answers)
  "The kernel package ANSWERS name, defaulting to linux-libre.  The symbol
has to be one the declaration's own imports resolve: the generated file binds
(gnu packages linux) and nothing else that carries kernels, so a kernel
outside it would fail there — after the answers had been reviewed and the
target prepared.  The check the answers make accepts exactly what this
lookup finds."
  (let ((kernel (answer-kernel-symbol answers)))
    (or (false-if-exception
         (variable-ref
          (module-variable (resolve-interface '(gnu packages linux)) kernel)))
        (answers-error
         (format #f "boot.kernel ~a is not a kernel package the declaration can import"
                 kernel)))))

(define (boot-initrd-extras answers)
  "The drivers `boot-initrd-modules' adds beyond the kernel's own defaults:
those of the file system holding the store, as this installer's table names
them, or the empty list when no table has an answer.  A type no table names
contributes nothing here; `store-driver-warning' is what tells the operator
about it."
  (let* ((store (store-file-system answers))
         (row (and store (fs-lookup (cdr store)))))
    (if row (fs-capability-kernel-modules row) '())))

(define (boot-initrd-modules answers)
  "The module list the initrd is declared with: the kernel's own defaults plus
the drivers for the file system holding the store.

Guix's `base-initrd' appends the drivers of every boot file system it
recognises, so for ext4, btrfs and xfs the two sources agree and the added
names change nothing at runtime -- `flat-linux-module-directory' drops the
duplicate.  Stating them anyway keeps the generated declaration readable on its
own, and stays correct for a type Guix's own table does not carry, which is
exactly the case where trusting that table ships an initrd with no driver at
all."
  (append (boot-initrd-extras answers)
          (base-initrd-modules (answer-kernel answers))))

(define (answer-package-names answers)
  "Return group, extra and manifest specifications in selection order."
  (let ((software (assq-ref (expand-package-manifest answers) 'software)))
    (append (append-map package-group-packages
                        (or (assq-ref software 'package-groups) '()))
            (or (assq-ref software 'extra-packages) '()))))

(define (answer-packages answers)
  "Keep plain package records unless a specification selects an output."
  (map (lambda (spec)
         (call-with-values
             (lambda () (specification->package+output spec #f))
           (lambda (package output)
             (if output (list package output) package))))
       (answer-package-names answers)))

;; The desktop environments the official Guix installer offers: four arrive
;; as system services, the rest as package sets.  The identifiers are the
;; answer form's; the names are the official ones.
(define (answer-environments answers)
  (let ((desktop (assq-ref answers 'desktop)))
    (if desktop
        (or (assq-ref desktop 'environments) '())
        '())))

(define (desktop-environment? answers)
  (pair? (answer-environments answers)))

(define (environment-needs-x? name)
  "Whether NAME needs an X server.

docs/pages.md page 6: X is a consequence of the environment, not a checkbox.
`sway` is Wayland and needs none; `gnome` brings its own session (Wayland with
an X compatibility layer it starts itself); the rest are X11 window managers
and cannot run without a server."
  ;; memq returns the tail of the list, which is true; `any' is happy with it
  ;; but a caller that serialises the answer is not, so say #t or #f plainly.
  (and (memq name '(icewm openbox awesome i3 ratpoison exwm)) #t))

(define (answers-need-x? answers)
  "Whether any chosen environment needs an X server."
  (any environment-needs-x? (answer-environments answers)))

(define (environment-service name)
  "The service NAME installs, or #f for the environments that are package
sets rather than services."
  (case name
    ((gnome) (service gnome-desktop-service-type))
    ((xfce) (service xfce-desktop-service-type))
    ((mate) (service mate-desktop-service-type))
    ((plasma) (service plasma-desktop-service-type))
    (else #f)))

(define (environment-packages name)
  "The packages NAME adds beyond its service, or '() for the services."
  (case name
    ((icewm) '("icewm"))
    ((openbox) '("openbox"))
    ((awesome) '("awesome"))
    ((i3) '("i3-wm" "i3status" "dmenu" "st"))
    ((ratpoison) '("ratpoison" "xterm"))
    ((exwm) '("emacs" "emacs-exwm" "emacs-desktop-environment"))
    ((sway) '("sway" "wmenu" "foot"))
    (else '())))

;; What the official installer adds to every desktop: fonts covering the
;; world's scripts, chosen for all locales rather than per-locale.
(define %desktop-font-packages
  '("font-google-noto" "font-google-noto-emoji" "font-sarasa-gothic"))

(define (answer-desktop-package-names answers)
  "The package specifications a desktop adds, as names: the official font
set plus the package sets of the environments that are not services."
  (if (not (desktop-environment? answers))
      '()
      (append %desktop-font-packages
              (append-map environment-packages
                          (answer-environments answers)))))

(define (answer-desktop-packages answers)
  (map specification->package (answer-desktop-package-names answers)))

(define (answer-keyboard answers)
  (and=> (assq-ref answers 'keyboard) keyboard-layout))

;; The groups a desktop user joins beyond the answers' own choice: the
;; devices a desktop talks to answer to these groups, and a user without
;; them cannot use audio, a camera or a plugged-in input device.
(define %desktop-user-groups '("input" "audio" "video"))

(define (supplementary-groups u desktop?)
  "The groups USER U joins beyond its primary one: the answers' choice, or
`wheel' when the answers say nothing.  A desktop user also joins the groups
the desktop's devices answer to, without duplicates."
  (let ((groups (or (assq-ref u 'groups) '("wheel"))))
    (if desktop?
        (delete-duplicates (append groups %desktop-user-groups))
        groups)))

(define (boot-serial? boot)
  "True when GRUB is asked to talk on a serial line."
  (any (lambda (key)
         (let ((terminals (assq-ref boot key)))
           (and (pair? terminals) (memq 'serial terminals))))
       '(terminal-outputs terminal-inputs)))

(define (make-bootloader-config bootloader targets timeout boot)
  "Build a bootloader-configuration carrying the terminals and the serial
line settings.  Without them a headless machine can neither see the menu nor
answer the passphrase prompt of an encrypted root."
  (let ((serial? (boot-serial? boot)))
    (bootloader-configuration
     (bootloader bootloader)
     (targets targets)
     (timeout timeout)
     (default-entry (or (assq-ref boot 'default-entry) 0))
     (terminal-outputs (or (assq-ref boot 'terminal-outputs) '()))
     (terminal-inputs (or (assq-ref boot 'terminal-inputs) '()))
     ;; GRUB needs a `serial' command before that terminal can be selected,
     ;; and the command takes the unit and the speed.
     (serial-unit (or (assq-ref boot 'serial-unit) (and serial? 0)))
     (serial-speed (or (assq-ref boot 'serial-speed) (and serial? 115200))))))

(define (boot-record boot disk)
  "Translate the boot section of an answer file into a
bootloader-configuration, or return #f for `none'."
  (let ((kind (assq-ref boot 'bootloader))
        (timeout (boot-menu-timeout boot)))
    (cond ((eq? kind 'none)
           ;; No bootloader at all: Guix writes the system and installs
           ;; nothing to start it, which is what an operator who keeps an
           ;; existing bootloader asked for (docs/testing.md, T8).
           #f)
          ((eq? kind 'grub-efi)
           (make-bootloader-config
            (if (equal? (assq 'update-nvram boot) '(update-nvram . #f))
                grub-efi-removable-bootloader
                grub-efi-bootloader)
            (list "/boot/efi") timeout boot))
          ((eq? kind 'grub-bios)
           ;; BIOS GRUB is installed into a *device*, never into a directory:
           ;; a target that is not a device path (a mount point, say) would be
           ;; turned into /dev/boot/efi and grub-install would refuse it.  Fall
           ;; back to the disk that holds the system.
           (let ((target (assq-ref boot 'target)))
             (make-bootloader-config
              grub-bootloader
              (list (if (and target (string-prefix? "/dev/" target))
                        target
                        disk))
              timeout boot)))
          (else
           (answers-error (format #f "unsupported bootloader: ~a" kind))))))

(define (answer-users users desktop?)
  "Map the answer users onto user-account records.  Every user gets the
`users' group and a home directory; a desktop user joins the groups the
desktop's devices answer to, and the administrative group is added by the
caller when the answers name it."
  (map
   (lambda (u)
     (user-account
      (name (assq-ref u 'name))
      (group (or (assq-ref u 'group) "users"))
      (supplementary-groups (supplementary-groups u desktop?))
      (home-directory (string-append "/home/" (assq-ref u 'name)))
      (password (assq-ref u 'password))))
   users))

(define (root-account answers)
  "The root account.  Its password comes from the answers when one was given;
otherwise root has no password, which is what an unattended install onto a
machine reachable only by console expects."
  (user-account
   (name "root")
   (group "root")
   (home-directory "/root")
   (password (assq-ref answers 'root-password))))

(define (uuid-type-for fs-type)
  "Map a file-system type name onto the UUID type that `string->uuid'
understands."
  (cond ((string=? fs-type "vfat") 'fat)
        ((string=? fs-type "ext2") 'ext2)
        ((string=? fs-type "ext3") 'ext3)
        ((string=? fs-type "ext4") 'ext4)
        ((string=? fs-type "btrfs") 'btrfs)
        (else 'dce)))

(define (file-system-by-label label type device-map)
  "Return the device for LABEL: a UUID object when DEVICE-MAP has read one
back from the freshly created file system, otherwise the label itself.  The
map is keyed by label strings, so the lookup is by `assoc-ref'."
  (let ((entry (assoc-ref device-map label)))
    (if (and entry (assq-ref entry 'uuid) (assq-ref entry 'type))
        (let* ((fs-type (assq-ref entry 'type))
               (uuid-type (uuid-type-for fs-type))
               (bv (string->uuid (assq-ref entry 'uuid) uuid-type)))
          (if bv
              (bytevector->uuid bv uuid-type)
              (file-system-label label)))
        (file-system-label label))))

;; Mount flags as mount(8) spells them, mapped onto the names Guix's
;; file-system record accepts.  noatime is a VFS flag rather than an ext4
;; parameter: handed to the file system driver it is refused at boot, by
;; which time the installation has long looked complete.
(define %mount-flags
  '(("ro" . read-only) ("read-only" . read-only)
    ("bind" . bind-mount) ("bind-mount" . bind-mount)
    ("nosuid" . no-suid) ("no-suid" . no-suid)
    ("nodev" . no-dev) ("no-dev" . no-dev)
    ("noexec" . no-exec) ("no-exec" . no-exec)
    ("noatime" . no-atime) ("no-atime" . no-atime)
    ("nodiratime" . no-diratime) ("no-diratime" . no-diratime)
    ("strictatime" . strict-atime) ("strict-atime" . strict-atime)
    ("lazytime" . lazy-time) ("lazy-time" . lazy-time)
    ("shared" . shared)))

(define (mount-flag-tokens text)
  (if (string? text)
      (string-tokenize text (char-set-complement (char-set #\,)))
      '()))

(define (mount-flags text)
  "The flags in TEXT, named as the file-system record wants them."
  (filter-map (lambda (token) (assoc-ref %mount-flags token))
              (mount-flag-tokens text)))

(define (mount-options text)
  "TEXT without its flags: what the file system driver itself takes, or #f
when there is nothing left."
  (let ((rest (filter-map (lambda (token)
                            (and (not (assoc-ref %mount-flags token)) token))
                          (mount-flag-tokens text))))
    (if (null? rest) #f (string-join rest ","))))

(define* (simple-file-systems answers device-map efi? #:optional dependency)
  "The file systems for `simple' storage mode: one ext4 root, plus an EFI
system partition on an EFI machine.  A BIOS machine has a BIOS Boot partition
instead, which carries no file system and is not mounted.  Devices are
addressed by UUID when the map knows them, by label otherwise."
  (let* ((storage (assq-ref answers 'storage))
         (fs (or (assq-ref storage 'filesystem) (fs-default)))
         (options (assq-ref storage 'options)))
    ;; A root inside a mapped device (LUKS, LVM) has to name it: the initrd
    ;; mounts file systems in dependency order, and a root mounted before its
    ;; container is opened is a root that is not there — the machine then drops
    ;; to the initrd's Guile rather than to its login prompt.
    (define (root-dependencies)
      (if dependency (list dependency) '()))
    (append
     (list (file-system
             (mount-point "/")
             (dependencies (root-dependencies))
             (device (if (encryption answers)
                         (string-append "/dev/mapper/" (crypt-name answers))
                         (file-system-by-label %root-label fs device-map)))
             (type fs)
             (flags (mount-flags options))
             (options (mount-options options))))
     (if efi?
         (list (file-system
                 (mount-point "/boot/efi")
                 (device (file-system-by-label %esp-label "vfat" device-map))
                 (type "vfat")))
         '()))))

(define (lvm-root-volume storage)
  "Return the volume named root in STORAGE, or #f."
  (find (lambda (volume) (equal? (assq-ref volume 'name) "root"))
        (or (assq-ref storage 'volumes) '())))

(define (lvm-file-systems storage device-map efi? dependency)
  "The file systems for `lvm' storage mode: one root inside the volume group,
carrying the file system and the mount options the answers chose, and the ESP
when the firmware starts from one.  A BIOS machine has no ESP — it boots from
the BIOS boot partition, which carries no file system — so declaring one would
mount a partition that does not exist."
  (let* ((label (or (let ((root (lvm-root-volume storage)))
                      (and root (assq-ref root 'label)))
                    %root-label))
         (fs (or (assq-ref storage 'filesystem) (fs-default)))
         (options (assq-ref storage 'options)))
    (append
     (list (file-system
            (mount-point "/")
            (dependencies (if dependency (list dependency) '()))
            (device (file-system-by-label label fs device-map))
            (type fs)
            (flags (mount-flags options))
            (options (mount-options options))))
     (if efi?
         (list (file-system
                (mount-point "/boot/efi")
                (device (file-system-by-label %esp-label "vfat" device-map))
                (type "vfat")))
         '()))))

(define (lvm-mapped-devices storage)
  "The volume group that holds the root volume.  Its only physical volume is
the second partition of the target disk; data volumes are assembled separately
and never merged into this one.

Guix's shape for LVM is its own: the source of a `lvm-device-mapping' is the
volume group's *name*, and the target is `VG-LV'.  Written the way a disk
mapping is written — a device as source, the volume group as target — the
initrd runs `vgchange` against the wrong argument, the group is never
activated, and the machine stops in the initrd complaining that the root
partition's UUID does not exist."
  (let ((vg (or (assq-ref storage 'volume-group) "vg0")))
    (list (mapped-device
            (source vg)
            (targets (list (string-append vg "-root")))
            (type lvm-device-mapping)))))

(define (render-assemble answers)
  "Translate the `assemble' section into mapped-device records.  Every entry
names the assembly by its own name and source; member disks are identified at
disk level by the caller.  mdadm arrays are not implemented yet: Guix has no
native declarative mdadm assembly, and the honest answer until one exists is
an explicit error."
  (map
   (lambda (entry)
     (let ((kind (assq-ref entry 'kind))
           (source (assq-ref entry 'source))
           (target (assq-ref entry 'target)))
       (unless (and source target)
         (answers-error "assemble entries need a source and a target"))
       (cond ((eq? kind 'luks)
              (mapped-device
               (source source)
               (targets (list target))
               (type luks-device-mapping)))
             ((eq? kind 'lvm)
              (mapped-device
               (source source)
               (targets (list target))
               (type lvm-device-mapping)))
             ((eq? kind 'md)
              (answers-error "mdadm assembly is not implemented yet; use btrfs RAID or wait for a declarative mdadm service"))
             (else
              (answers-error (format #f "unknown assembly kind: ~a" kind))))))
   (or (assq-ref answers 'assemble) '())))

(define (crypt-source device-map)
  "The source of the root LUKS container: its LUKS UUID when the storage step
read one back.  GRUB only emits a cryptomount command for a UUID source, so a
device path is not a weaker alternative — it is an unbootable declaration.  A
missing entry means nothing has been prepared yet (review, `--dry-run'); the
serializer refuses to write such a declaration rather than guessing."
  (let ((entry (assoc-ref device-map "gradus-crypt")))
    (and entry (assq-ref entry 'uuid)
         (uuid (assq-ref entry 'uuid) 'luks))))

(define (crypt-container-known? device-map)
  "True when DEVICE-MAP carries the LUKS container's UUID."
  (let ((entry (assoc-ref device-map "gradus-crypt")))
    (and entry (assq-ref entry 'uuid))))

(define (root-mapped-device answers device-map)
  "The mapped device that opens the encrypted root described by ANSWERS, using
DEVICE-MAP for the container's identity."
  (mapped-device
   (source (crypt-source device-map))
   (targets (list (crypt-name answers)))
   (type luks-device-mapping)))

(define (data-volume-device spec fs-type)
  "Turn a data-volume device specification into a file-system device.  The
spec is `uuid:STRING' or `label:STRING'; a UUID is preferred because a label
survives reformatting and a UUID does not."
  (cond ((string-prefix? "uuid:" spec)
         (let* ((uuid-string (string-drop spec 5))
                (uuid-type (uuid-type-for fs-type))
                (bv (string->uuid uuid-string uuid-type)))
           (if bv
               (bytevector->uuid bv uuid-type)
               (answers-error (format #f "invalid UUID: ~a" uuid-string)))))
        ((string-prefix? "label:" spec)
         (file-system-label (string-drop spec 6)))
        (else
         (answers-error
          (format #f "data volumes must be addressed as uuid: or label:, not ~a"
                  spec)))))

(define (gnu-directory-file-systems mount-point device type)
  "The two entries the gnu-directory mark adds beside MOUNT-POINT's own.

The device mounted at /gnu first, so the bootloader's `search' finds a
non-bind mount the store lives under -- Guix's `store-file-system' ignores
binds, and without this declaration GRUB searches the root file system,
where the store is not, and the boot dies with `initrd.img: not found'.  The
device's gnu/ directory bound over /gnu second, which is what the running
system actually sees.

Everything about these two is fixed rather than configured, because every way
of getting it wrong has already been got wrong on a real machine: the plain
mount must precede the bind that covers it or the store's links are written
through the view that is later covered and dangle; both are boot file systems
so the initrd mounts them before switch-root, which is what makes the bind's
source exist in time; the source is spelled as the initrd sees it, since Guix
prefixes a bind's target with the initrd root and never its source, and
/data/gnu is a path the initrd does not have; and the bind carries no
dependency clause, because ordering it that way deferred it forever and took
user-processes, elogind and sshd down with it."
  ;; The source is computed outside the record form.  A field spec binds its
  ;; own name for the rest of the form, so `(mount-point "/gnu")' shadows the
  ;; MOUNT-POINT argument and the source silently became /root/gnu/gnu rather
  ;; than /root/data/gnu -- a bind the initrd accepts and the running system
  ;; then cannot use.
  (let ((source (string-append "/root" mount-point "/gnu")))
    (list
     (file-system
       (mount-point "/gnu")
       (device device)
       (type type)
       (create-mount-point? #t)
       (needed-for-boot? #t))
     (file-system
       (mount-point "/gnu")
       (device source)
       (type "none")
       (flags (list (quote bind-mount)))
       (create-mount-point? #t)
       (needed-for-boot? #t)))))

(define (data-volume-file-systems storage)
  "Adopt the data volumes named in STORAGE: they are mounted, never created.
A volume names its device as uuid:STRING (preferred) or label:STRING.

A volume carrying the gnu-directory mark also earns the two entries the mark
derives, and becomes a boot file system itself: the initrd has to mount it
before switch-root or the bind's source does not exist when the bind runs."
  (append-map
   (lambda (volume)
     (let* ((type (assq-ref volume 'type))
            (mount-point (assq-ref volume 'mount-point))
            (spec (assq-ref volume 'device))
            (marked? (assq-ref volume 'gnu-directory)))
       (unless (and mount-point type spec)
         (answers-error "data volumes need a mount-point, a type and a device"))
       (let ((device (data-volume-device spec type)))
         (cons (file-system
                 (mount-point mount-point)
                 (device device)
                 (type type)
                 (needed-for-boot? (if marked? #t #f))
                 (create-mount-point? #t))
               (if marked?
                   (gnu-directory-file-systems mount-point device type)
                   '())))))
   (or (assq-ref storage 'data-volumes) '())))

(define (authorized-keys answers)
  "The signing-key files from the answers, as file-like objects.  A mirror of
official store paths needs none; an independent builder does."
  (map (lambda (path) (local-file path)) (selection-signing-keys answers)))

(define (proxy-environment answers)
  "The declaration's environment field: the proxy from the answers as the
\"NAME=value\" strings a Guix configuration takes.  The model itself lives in
`selection.scm'; this is only its presentation to Guix."
  (map (lambda (pair) (string-append (car pair) "=" (cdr pair)))
       (selection-proxy-environment answers)))

(define (guix-service-for answers)
  "The guix-service-type modification that carries the answers' sources and
proxy into the installed system."
  (let ((urls (selection-substitute-urls answers))
        (keys (authorized-keys answers))
        (environment (proxy-environment answers)))
    (lambda (config)
      (guix-configuration
       (inherit config)
       (substitute-urls (if (null? urls)
                            (guix-configuration-substitute-urls config)
                            urls))
       (authorized-keys (if (null? keys)
                            (guix-configuration-authorized-keys config)
                            keys))
       (environment (append environment
                            (guix-configuration-environment config)))))))


;;; Schema version 2: the settings the page set collects that schema 1 had
;;; no key for.  Each one lands in the declaration or it is not collected.

(define (root-ssh-permit answers)
  "The `permit-root-login' value the answers ask for.  `disabled' is #f,
which is also the field's default; it is still written so that the
declaration says what was decided rather than what was inherited."
  (case (assq-ref answers 'root-ssh)
    ((key-only) 'prohibit-password)
    ((password) #t)
    (else #f)))

(define (answer-authorized-keys answers)
  "The `authorized-keys' of sshd: the keys of every user in the answers, plus
root's own list when root may log in with one.

Each key becomes a store file rather than a string.  sshd's builder reads
every entry with `call-with-input-file', so a key handed over as text is a
path it cannot open, and the install fails inside a derivation that names
neither the field nor the file."
  (let ((user-keys
         (filter-map
          (lambda (u)
            (let ((keys (assq-ref u 'ssh-keys)))
              (and (pair? keys) (cons (assq-ref u 'name) keys))))
          (or (assq-ref answers 'users) '())))
        (root-keys (assq-ref answers 'root-ssh-keys)))
    (if (pair? root-keys)
        (cons (cons "root" root-keys) user-keys)
        user-keys)))

(define (authorized-key-files entries)
  "ENTRIES as sshd's service wants them: `(user file ...)', every key a store
file.  The service's builder reads each entry with `call-with-input-file', so
a key handed over as text is a path it cannot open."
  (map (lambda (entry)
         (cons (car entry)
               (map (lambda (key) (plain-file "authorized-key.pub" key))
                    (cdr entry))))
       entries))

(define (answer-openssh answers)
  "The sshd of the target.  Root's access is a decision of the answers, not
a default inherited from the service's own."
  (service openssh-service-type
           (openssh-configuration
            (permit-root-login (root-ssh-permit answers))
            (authorized-keys
             (authorized-key-files (answer-authorized-keys answers))))))

(define (answer-network answers)
  "The network service of a headless target: a static address when the
answers give one, dhcp otherwise.  A desktop leaves networking to
NetworkManager, and two network managers on one host is not a
configuration, so the caller only reaches this for a headless target.

The answers keep contract.md's single (network …) even though the page
collects a connections table: one interface's addressing is expressible,
several are not, and the page says so."
  (let ((network (assq-ref answers 'network)))
    (if (eq? (and network (assq-ref network 'management)) 'static)
        (let ((interface (assq-ref network 'interface))
              (address (assq-ref network 'address))
              (gateway (assq-ref network 'gateway))
              (servers (or (assq-ref network 'name-servers) '())))
          (service static-networking-service-type
                   (list
                    (static-networking
                     (addresses (list (network-address
                                       (device interface)
                                       (value address))))
                     (routes (list (network-route
                                    (destination "default")
                                    (gateway gateway))))
                     (name-servers servers)))))
        (service dhcpcd-service-type))))

(define (answer-ntp answers)
  "The time service of a headless target, or none.  `off' and `once' install
no service at all: the answers asked for no daemon, and installing one anyway
would be a setting the declaration silently adds.  A desktop carries the same
decision differently: its base list runs an ntp daemon already, so the policy
removes it there (see `ntp-policy')."
  (let ((ntp (assq-ref answers 'ntp)))
    (cond ((and (pair? ntp) (eq? (assq-ref ntp 'policy) 'off)) '())
          ((and (pair? ntp) (eq? (assq-ref ntp 'policy) 'once)) '())
          ((eq? ntp #f) '())
          ((and (pair? ntp) (assq-ref ntp 'servers))
           (list (service ntp-service-type
                          (ntp-configuration
                           (servers (map (lambda (name)
                                           (ntp-server (address name)))
                                         (assq-ref ntp 'servers)))))))
          (else (list (service ntp-service-type))))))

;; The console font that makes a locale's own letters legible on the virtual
;; terminals, or #f when the default Latin font is already enough.
;;
;; %base-services gives every tty %default-console-font, which carries Latin
;; only: a machine installed for Russian, Greek, Ukrainian and their
;; neighbours shows tofu on tty1 the moment it boots.  The official installer
;; answers this the same way (gnu/installer/services.scm), by naming a font
;; with the Greek and Cyrillic ranges for the locales that need one.
(define %native-console-font
  '((el . "LatGrkCyr-8x16")             ; Greek
    (be . "LatGrkCyr-8x16")             ; Cyrillic below
    (bg . "LatGrkCyr-8x16")
    (kk . "LatGrkCyr-8x16")
    (ky . "LatGrkCyr-8x16")
    (mk . "LatGrkCyr-8x16")
    (mn . "LatGrkCyr-8x16")
    (ru . "LatGrkCyr-8x16")
    (sr . "LatGrkCyr-8x16")
    (tg . "LatGrkCyr-8x16")
    (uk . "LatGrkCyr-8x16")))

(define (console-font-for answers)
  "The font name the answers' locale needs on the virtual terminals, or #f.
The locale is `language_TERRITORY.codeset'; only the language decides, because
script follows the language and not the territory."
  (let* ((locale (or (assq-ref answers 'locale) "en_US.utf8"))
         ;; "ru_RU.utf8" -> "ru".  A locale with no territory ("C") has no
         ;; language to match and falls through to the default font.
         (language (car (string-split locale (char-set #\_ #\.)))))
    (and language (not (string-null? language))
         (assoc-ref %native-console-font (string->symbol language)))))

(define (with-console-font answers services)
  "SERVICES with the console font the answers' locale needs, or SERVICES
unchanged when the default Latin font is enough for it.

The list is filtered rather than extended: console-font-service-type extends
by appending, so a second service carrying the same ttys would provision
`console-font-tty1' twice and Shepherd would refuse to start.  Replacing the
value of the service %base-services already supplies keeps one provision per
tty."
  (let ((font (console-font-for answers)))
    (if (not font)
        services
        (map (lambda (entry)
               (if (eq? (service-kind entry) console-font-service-type)
                   (service console-font-service-type
                            (map (lambda (pair) (cons (car pair) font))
                                 (service-value entry)))
                   entry))
             services))))

(define (ntp-policy answers)
  "The ntp policy the answers state: `off', `once' or `daemon'.  A missing
policy, and the schema-1 shorthand `(ntp . #t)', mean the contract's default:
a daemon runs."
  (or (and=> (assq-ref answers 'ntp)
             (lambda (ntp) (and (pair? ntp) (assq-ref ntp 'policy))))
      'daemon))

(define (ntp-service-for answers)
  "The ntp-service-type modification that carries the answers' servers: a
desktop runs the ntp service %desktop-services provides, so named servers
become an override on it rather than a second service (#105).  With none
named, the configuration returns unchanged."
  (lambda (config)
    (let ((servers (or (and=> (assq-ref answers 'ntp)
                              (lambda (ntp)
                                (and (pair? ntp) (assq-ref ntp 'servers))))
                       '())))
      (if (pair? servers)
          (ntp-configuration
           (inherit config)
           (servers (map (lambda (name) (ntp-server (address name))) servers)))
          config))))

(define (mount-options-with-subvol options name)
  "OPTIONS with its subvol entry replaced by NAME, so that a subvolume of a
partition keeps the partition's other options."
  (let ((parts (filter (lambda (option)
                         (not (string-prefix? "subvol=" option)))
                       (if (and options (string? options) (not (string-null? options)))
                           (string-split options #\,)
                           '()))))
    (string-join (append parts (list (string-append "subvol=" name))) ",")))

(define (mount-file-systems answers device-map)
  "The file systems declared by storage.mounts, plus one per btrfs
subvolume.  Each is addressed by UUID when the storage step read one back,
by label otherwise, and every one of them carries the options the answers
gave.

A partition carrying the gnu-directory mark also earns the two entries the
mark derives, and becomes a boot file system itself: the initrd has to mount
it before switch-root or the bind's source does not exist when the bind runs."
  (append-map
   (lambda (labelled)
     (let* ((label (car labelled))
            (partition (cdr labelled))
            (type (assq-ref partition 'filesystem))
            (options (assq-ref partition 'options))
            (device (file-system-by-label label type device-map))
            (mount-point (assq-ref partition 'mount-point))
            (marked? (assq-ref partition 'gnu-directory))
            (fs-type (or type (fs-default)))
            (base (file-system
                   (mount-point mount-point)
                   (device device)
                   (type fs-type)
                   (flags (mount-flags options))
                   (options (mount-options options))
                   (needed-for-boot? (if marked? #t #f))))
            (subvolumes (assq-ref partition 'subvolumes)))
       (append
        (list base)
        (if (and subvolumes (string=? (or type "") "btrfs"))
            (map (lambda (sub)
                   (file-system
                    (mount-point (assq-ref sub 'mount-point))
                    (device device)
                    (type "btrfs")
                    (flags (mount-flags options))
                    (options (mount-options
                              (mount-options-with-subvol
                               options (assq-ref sub 'name))))))
                 subvolumes)
            '())
        (if marked?
            (gnu-directory-file-systems mount-point device fs-type)
            '()))))
   (mount-partitions (assq-ref answers 'storage))))

(define (certificate-environment answers)
  "The environment entries that point git and the Guix daemon at the bundle
the installer left in /etc/gradus, or none when the answers named no
certificate.  The bundle is written there rather than into /etc/ssl because
the system profile owns that directory."
  (if (and (assq-ref answers 'source)
           (assq-ref (assq-ref answers 'source) 'tls-certificates))
      (list "SSL_CERT_FILE=/etc/gradus/ca-certificates.crt"
            "GIT_SSL_CAINFO=/etc/gradus/ca-certificates.crt"
            "CURL_CA_BUNDLE=/etc/gradus/ca-certificates.crt")
      '()))

(define (render-answers/devices answers device-map)
  "Render a validated answer form into an operating-system declaration.
DEVICE-MAP is the label-keyed map returned by the storage step; labels for
which a UUID is known become UUID devices in the declaration.  The result is a
plain record: nothing is installed by this procedure."
  (let* ((boot (assq-ref answers 'boot))
         (storage (assq-ref answers 'storage))
         (users (assq-ref answers 'users))
         (mode (assq-ref storage 'mode))
         ;; Built once: the same records are declared and named as a dependency
         ;; by the file systems that live on them.
         (mapped (append (if (eq? mode 'lvm) (lvm-mapped-devices storage) '())
                         (if (and (encryption answers)
                                  (crypt-container-known? device-map))
                             (list (root-mapped-device answers device-map))
                             '())
                         (render-assemble answers)))
         (root-dependency (and (pair? mapped) (car mapped)))
         ;; The base list a desktop's services start from: %desktop-services,
         ;; minus its ntp daemon when the answers say `off' or `once'.  Those
         ;; policies mean no time service at all, and %desktop-services
         ;; provides one unconditionally; the ntp-configuration record has no
         ;; enable field, so an override cannot express "none" and the
         ;; service must leave the list instead — filtering the base is what
         ;; keeps the answer from being silently dropped.
         (desktop-base (if (and (desktop-environment? answers)
                                (memq (ntp-policy answers) '(off once)))
                           (filter (lambda (service)
                                     (not (eq? (service-kind service)
                                               ntp-service-type)))
                                   %desktop-services)
                           %desktop-services)))
    (unless (memq mode '(simple lvm))
      (answers-error (format #f "storage mode not implemented: ~a" mode)))
    (operating-system
      (host-name (or (assq-ref answers 'host-name) "gradus"))
      (timezone (or (assq-ref answers 'timezone) "UTC"))
      (locale (or (assq-ref answers 'locale) "en_US.utf8"))
      (kernel (answer-kernel answers))
      (initrd-modules (boot-initrd-modules answers))
      (keyboard-layout (answer-keyboard answers))
      (kernel-arguments (or (assq-ref boot 'extra-kernel-arguments) '()))
      (packages (append (answer-packages answers)
                        (answer-desktop-packages answers)
                        %base-packages))
      (bootloader (boot-record boot (assq-ref storage 'disk)))
      (mapped-devices mapped)
      (swap-devices
       (if (> (swap-size answers) 0)
           (list (swap-space
                  (target (file-system-label "gradus-swap"))))
           '()))
      ;; Guix's %base-file-systems carries the pseudo file systems every
      ;; Linux system needs (/dev/pts, /dev/shm, /sys/kernel/debug, efivars,
      ;; /gnu/store): a declaration without them loses them.  Append the
      ;; entries the answers do not already declare, by mount point — a
      ;; data volume may legitimately declare /gnu/store itself (#108).
      (file-systems
       (let* ((declared (append (if (eq? mode 'lvm)
                                    (lvm-file-systems
                                     storage device-map
                                     (eq? (assq-ref boot 'bootloader) 'grub-efi)
                                     root-dependency)
                                    (simple-file-systems
                                     answers device-map
                                     (eq? (assq-ref boot 'bootloader)
                                          'grub-efi)
                                     root-dependency))
                                (mount-file-systems answers device-map)
                                (data-volume-file-systems storage)))
               (points (map file-system-mount-point declared)))
         (append declared
                 (filter (lambda (fs)
                           (not (member (file-system-mount-point fs) points)))
                         %base-file-systems))))
      (services
       (append (list (answer-openssh answers))
               ;; A desktop brings NetworkManager through %desktop-services;
               ;; two network managers on one host is not a configuration.
               (if (desktop-environment? answers)
                   '()
                   (list (answer-network answers)))
               ;; A desktop runs ntp through %desktop-services already, so
               ;; adding one is providing the service twice (#105): the
               ;; answers' servers, when any are named, become an override
               ;; inside `modify-services' below.  A headless target has no
               ;; ntp in %base-services, so the plain service carries them.
               (if (desktop-environment? answers)
                   '()
                   (answer-ntp answers))
               (filter-map environment-service (answer-environments answers))
               ;; X is added only for an environment that cannot run without
               ;; it: a pure-Wayland target must not be given an X server it
               ;; will never start (docs/pages.md, page 6).
               (if (and (answers-need-x? answers)
                        (answer-keyboard answers))
                   (list (set-xorg-configuration
                          (xorg-configuration
                           (keyboard-layout (answer-keyboard answers)))))
                   '())
               ;; `modify-services' takes syntactic clauses, and Guix raises
               ;; when a clause names a service type the list does not
               ;; provide.  %desktop-services runs ntp; %base-services does
               ;; not.  So the two branches are spelled out: the desktop one
               ;; carries the ntp override (#105) — the answers' servers,
               ;; when any are named, replace the stock ones, and with none
               ;; the clause body returns the configuration unchanged —
               ;; while the headless one carries no ntp clause at all: the
               ;; plain service above is the headless target's only ntp.
               ;; A policy of `off' or `once' has already removed the ntp
               ;; service from the desktop base, so its override clause goes
               ;; with it: a clause naming a service the list does not
               ;; provide would raise.
               (with-console-font
                answers
                (if (desktop-environment? answers)
                    (if (memq (ntp-policy answers) '(off once))
                        (modify-services desktop-base
                          (guix-service-type config =>
                                             ((guix-service-for answers)
                                              config)))
                        (modify-services desktop-base
                          (guix-service-type config =>
                                             ((guix-service-for answers)
                                              config))
                          (ntp-service-type config =>
                                            ((ntp-service-for answers)
                                             config))))
                    (modify-services %base-services
                      (guix-service-type config =>
                                         ((guix-service-for answers) config)))))))
      ;; No `groups' field: the default (%base-groups) already carries root,
      ;; wheel and users, and replacing it would strip system accounts of
      ;; theirs.
      (users (cons (root-account answers)
                   (answer-users users (desktop-environment? answers)))))))

(define (render-answers answers)
  "Render ANSWERS without a device map: file systems fall back to labels."
  (render-answers/devices answers '()))
