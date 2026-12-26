;;; gradus/serialize.scm — a standalone declaration from the answers.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.
;;;
;;; The rendered operating-system is an in-memory record; `guix system init'
;;; needs a file, and that file must stand on its own after the installer is
;;; gone.  This module writes such a file from the answers and the device map.
;;; It covers the simple storage mode: identity, users, file systems with their
;;; UUIDs, the bootloader, and the Guix service with substitute URLs and proxy
;;; environment.  Signing keys are added with the source-page slice.

(define-module (gradus serialize)
  #:use-module (ice-9 format)
  #:use-module (ice-9 string-fun)
  #:use-module (gnu system)
  #:use-module (gnu system file-systems)
  #:use-module (gnu system uuid)
  #:use-module (gnu bootloader)
  #:use-module (gnu bootloader grub)
  #:use-module (gnu system mapped-devices)
  #:use-module (gradus answers)
  #:use-module (gradus render)
  #:use-module (gradus selection)
  #:use-module (srfi srfi-1)
  #:export (serialize-answers
            serialize-to-file
            declaration-summary))

;; The summary reader walks the written form, not the answers: after an edit
;; the file is the truth, and a display that keeps showing the answers would
;; show a system nobody is about to install.

(define (form-ref tree key)
  "The first (KEY ...) form anywhere in TREE, or #f."
  (cond ((pair? tree)
         (if (and (pair? (car tree)) (eq? (caar tree) key))
             (car tree)
             (or (form-ref (car tree) key)
                 (form-ref (cdr tree) key))))
        (else #f)))

(define (forms-ref tree key)
  "Every (KEY ...) form anywhere in TREE, in document order."
  (cond ((pair? tree)
         (append (if (and (pair? (car tree)) (eq? (caar tree) key))
                     (list (car tree))
                     '())
                 (forms-ref (car tree) key)
                 (forms-ref (cdr tree) key)))
        (else '())))

(define (quoted-value form)
  "The value of a (key 'value) form, unwrapping the quote."
  (let ((value (cadr form)))
    (if (and (pair? value) (eq? (car value) 'quote))
        (cadr value)
        value)))

(define (declaration-summary path)
  "Read the declaration at PATH and return its identity as an alist:
host-name, timezone, locale, keyboard, bootloader, users, packages and
substitute-urls.  Values are strings, except users, packages and
substitute-urls, which are lists of strings.  A field the file does not
carry is absent from the alist; a file that is not a declaration raises."
  (let* ((forms (call-with-input-file path
                   (lambda (port)
                     (let loop ((acc (quote ())))
                       (let ((form (read port)))
                         (if (eof-object? form)
                             (reverse acc)
                             (loop (cons form acc))))))))
         (form (find (lambda (candidate)
                       (and (pair? candidate)
                            (eq? (car candidate) (quote operating-system))))
                     forms)))
    (unless form
      (error "not a system declaration" path))
    (let* ((body (cdr form))
           (top (lambda (key)
                  (let ((cell (assq key body)))
                    (and cell (pair? (cdr cell)) (cadr cell)))))
           (account-names (lambda (key)
                            (let ((cell (assq key body)))
                              (if cell
                                  (filter-map
                                   (lambda (sub)
                                     (let ((name (form-ref sub (quote name))))
                                       (and name (cadr name))))
                                   (cdr cell))
                                  (quote ())))))
           (keyboard-value
            (let ((outer (form-ref body (quote keyboard-layout))))
              (let ((inner (and outer (pair? (cdr outer)) (cadr outer))))
                (cond ((and (pair? inner)
                            (eq? (car inner) (quote xkb-layout))
                            (pair? (cdr inner)))
                       (cadr inner))
                      ((and (pair? inner)
                            (eq? (car inner) (quote keyboard-layout))
                            (pair? (cdr inner))
                            (pair? (cadr inner)))
                       (let ((entry (assq (quote layout) (cadr inner))))
                         (and entry (cdr entry))))
                      (else #f)))))
           (bootloader-name
            (let ((value (top (quote bootloader))))
              (cond ((symbol? value) value)
                    ((pair? value)
                     (let ((inner (form-ref value (quote bootloader))))
                       (and inner (pair? (cdr inner)) (cadr inner)))))))
           (packages-tree (let ((cell (assq (quote packages) body)))
                            (and cell (cdr cell))))
           (direct-packages
            (filter-map (lambda (form)
                          (and (pair? (cdr form)) (string? (cadr form))
                               (cadr form)))
                        (forms-ref packages-tree
                                   (quote specification->package))))
           (quoted-packages
            (find (lambda (form)
                    (and (pair? (cdr form))
                         (pair? (cadr form))
                         (every string? (cadr form))))
                  (forms-ref packages-tree (quote quote))))
           (urls (form-ref body (quote substitute-urls))))
      (append
       (let ((value (top (quote host-name))))
         (if value (list (cons (quote host-name) value)) (quote ())))
       (let ((value (top (quote timezone))))
         (if value (list (cons (quote timezone) value)) (quote ())))
       (let ((value (top (quote locale))))
         (if value (list (cons (quote locale) value)) (quote ())))
       (if keyboard-value
           (list (cons (quote keyboard) keyboard-value))
           (quote ()))
       (if bootloader-name
           (list (cons (quote bootloader) (symbol->string bootloader-name)))
           (quote ()))
       (list (cons (quote users) (account-names (quote users))))
       (list (cons (quote packages)
                   (append direct-packages
                           (if quoted-packages
                               (cadr quoted-packages)
                               (quote ())))))
       (list (cons (quote substitute-urls)
                   (if urls (quoted-value urls) (quote ()))))
       (list (cons (quote environments) (declaration-environments body)))))))


;; The environments the declaration installs: the four service types by
;; their service call, the package sets by each set's marker package.
(define %service-environments
  '((gnome-desktop-service-type . gnome)
    (xfce-desktop-service-type . xfce)
    (mate-desktop-service-type . mate)
    (plasma-desktop-service-type . plasma)))

(define %package-set-markers
  '(("icewm" . icewm) ("openbox" . openbox) ("awesome" . awesome)
    ("i3-wm" . i3) ("ratpoison" . ratpoison)
    ("emacs-exwm" . exwm) ("sway" . sway)))

(define (declaration-environments body)
  "The desktop environments installed by the declaration BODY, as symbols."
  (let* ((services (form-ref body 'services))
         (from-services
          (filter-map
           (lambda (call)
             (and (pair? call)
                  (eq? (car call) 'service)
                  (pair? (cdr call))
                  (assq-ref %service-environments (cadr call))))
           (forms-ref services 'service)))
         (names (let* ((cell (assq 'packages body))
                       (tree (and cell (cdr cell))))
                  (let ((quoted (find (lambda (form)
                                        (and (pair? (cdr form))
                                             (pair? (cadr form))
                                             (every string? (cadr form))))
                                      (forms-ref tree 'quote))))
                    (if quoted (cadr quoted) '()))))
         (from-packages
          (filter-map
           (lambda (marker)
             (and (member (car marker) names) (cdr marker)))
           %package-set-markers)))
    (delete-duplicates (append from-services from-packages))))

(define (emit-user port user)
  (format port "    (user-account~%")
  (format port "      (name ~s)~%" (assq-ref user (quote name)))
  (format port "      (group ~s)~%" (or (assq-ref user (quote group)) "users"))
  (format port "      (supplementary-groups (quote ~s))~%"
          (or (assq-ref user (quote groups)) (list "wheel")))
  (format port "      (home-directory ~s)~%"
          (string-append "/home/" (assq-ref user (quote name))))
  ;; The password is already a crypt hash; without it the account is
  ;; locked, so the field is only emitted when an answer provides one.
  (when (assq-ref user (quote password))
    (format port "      (password ~s)~%" (assq-ref user (quote password))))
  (format port "      )~%"))

(define (emit-file-system port fs named)
  (let ((device (file-system-device fs)))
    (format port "    (file-system~%")
    (format port "      (mount-point ~s)~%" (file-system-mount-point fs))
    (cond ((uuid? device)
           (format port "      (device (uuid ~s '~a))~%"
                   (uuid->string device) (uuid-type device)))
          ((file-system-label? device)
           (format port "      (device (file-system-label ~s))~%"
                   (file-system-label->string device)))
          (else
           (format port "      (device ~s)~%"
                   (file-system-device->string device))))
    (format port "      (type ~s)~%" (file-system-type fs))
    ;; Mount options are part of the file system, not an afterthought: the
    ;; /gnu preset and every re-used volume are expressed here.
    (let ((flags (file-system-flags fs))
          (options (file-system-options fs)))
      (when (pair? flags)
        (format port "      (flags '~s)~%" flags))
      (when (and options (string? options) (not (string-null? options)))
        (format port "      (options ~s)~%" options)))
    ;; The remaining fields are not decoration.  `%base-file-systems' sets them
    ;; per entry and their defaults are not neutral: `check?' defaults to #t and
    ;; `create-mount-point?' to #f, so a pseudo file system written back without
    ;; them asks to be fsck'd and refuses to be created.  A BIOS machine has no
    ;; EFI runtime, so efivarfs cannot mount at all -- `mount-may-fail? #t' is
    ;; what keeps that from stopping the boot.  Dropping it here stopped the
    ;; machine at four seconds with no message naming the cause.
    (let ((mount? (file-system-mount? fs))
          (may-fail (file-system-mount-may-fail? fs))
          (needed (file-system-needed-for-boot? fs))
          (check (file-system-check? fs))
          (skip-check (file-system-skip-check-if-clean? fs))
          (repair (file-system-repair fs))
          (create (file-system-create-mount-point? fs)))
      (unless (eq? mount? #t)
        (format port "      (mount? ~s)~%" mount?))
      (when may-fail
        (format port "      (mount-may-fail? #t)~%"))
      (when needed
        (format port "      (needed-for-boot? #t)~%"))
      (unless (eq? check #t)
        (format port "      (check? ~s)~%" check))
      (unless (eq? skip-check #t)
        (format port "      (skip-check-if-clean? ~s)~%" skip-check))
      (unless (eq? repair 'preen)
        (format port "      (repair ~s)~%" repair))
      (when create
        (format port "      (create-mount-point? #t)~%")))
    ;; The boot file systems are the ones the initrd mounts, and it opens only
    ;; the mappings they depend on.  A root that names no mapping leaves the
    ;; volume group inactive, and the machine stops in the initrd saying the
    ;; root partition does not exist.
    (let ((dependencies (file-system-dependencies fs)))
      (when (pair? dependencies)
        (format port "      (dependencies (list ~a))~%"
                (string-join
                 (map (lambda (device)
                        (cond ((assq device named) => cdr)
                              (else
                               (error "file system depends on an undeclared mapping"
                                      device))))
                      dependencies)
                 " "))))
    (format port "    )~%")))

(define (emit-services port answers)
  (let ((urls (selection-substitute-urls answers))
        (environment (append (proxy-environment answers)
                             (certificate-environment answers))))
    (format port "  (services~%")
    (format port "   (append~%")
    (let* ((network (or (assq-ref answers 'network) '()))
           (static? (eq? (assq-ref network 'management) 'static))
           (desktop? (desktop-environment? answers))
           ;; A policy of `off' or `once' keeps no daemon running, on a
           ;; desktop as on a headless target; every other answer leaves the
           ;; base list's daemon in place.
           (ntp-daemon? (not (memq (ntp-policy answers) '(off once))))
           (keyboard (assq-ref answers 'keyboard)))
      (format port "    (list (service openssh-service-type~%")
      (format port "     (openssh-configuration~%")
      ;; A symbol here is a value, not a variable: `~s' would write it bare
      ;; and the generated declaration would then look up an unbound name.
      (let ((permit (root-ssh-permit answers)))
        (format port "      (permit-root-login ~a)~%"
                (if (symbol? permit)
                    (format #f "'~s" permit)
                    (format #f "~s" permit))))
      ;; sshd's builder reads every key with `call-with-input-file', so a key
      ;; is emitted as a store file, not as text: `(user file ...)' is the
      ;; shape the service matches on.
      (let ((entries (answer-authorized-keys answers)))
        (format port "      (authorized-keys~%        (list~%")
        (for-each
         (lambda (entry index)
           (format port "          (list ~s~%" (car entry))
           (for-each
            (lambda (key n)
              (format port "                   (plain-file ~s ~s)~%"
                      (format #f "gradus-key-~a-~a.pub" index n)
                      key))
            (cdr entry)
            (iota (length (cdr entry))))
           (format port "                   )~%"))
         entries
         (iota (length entries)))
        (format port "          ))~%")
        ;; closes openssh-configuration, then the service that holds it
        (format port "      )~%")
        (format port "     )~%"))
      ;; A desktop leaves networking to NetworkManager, which comes with
      ;; %desktop-services: neither dhcpcd nor static-networking joins it.
      (unless desktop?
        (if static?
            (format port "          (service static-networking-service-type~%           (list (static-networking~%                   (addresses (list (network-address~%                                 (device ~s)~%                                 (value ~s))))~%                   (routes (list (network-route~%                                  (destination \"default\")~%                                  (gateway ~s))))~%                   (name-servers '~s))))~%"
                    (assq-ref network 'interface)
                    (assq-ref network 'address)
                    (assq-ref network 'gateway)
                    (or (assq-ref network 'name-servers) '()))
            (format port "          (service dhcpcd-service-type)~%")))
      ;; `off' and `once' install no service: the answers asked for no
      ;; daemon, and writing one anyway would add a setting nobody chose.
      ;; A desktop runs ntp through %desktop-services already, so no second
      ;; service is emitted for one: its servers, when the answers name
      ;; any, are written inside the `modify-services' override below
      ;; (#105) — and under a policy of `off' or `once' the override is
      ;; written no more than the service, the base list being filtered
      ;; there instead.
      (let ((ntp (assq-ref answers 'ntp)))
        (unless (or desktop?
                    (eq? ntp #f)
                    (and (pair? ntp) (memq (assq-ref ntp 'policy) '(off once))))
          (let ((servers (and (pair? ntp) (assq-ref ntp 'servers))))
            (if (pair? servers)
                (format port
                        "          (service ntp-service-type~%           (ntp-configuration~%                   (servers (list~%~{                    (ntp-server (address ~s))~}))))~%"
                        servers)
                (format port "          (service ntp-service-type)~%")))))
      ;; The environments that are services, spelled the way render.scm
      ;; builds them (keep the two lists in step).
      (for-each
       (lambda (environment)
         (let ((type (case environment
                       ((gnome) "gnome-desktop-service-type")
                       ((xfce) "xfce-desktop-service-type")
                       ((mate) "mate-desktop-service-type")
                       ((plasma) "plasma-desktop-service-type")
                       (else #f))))
           (when type
             (format port "          (service ~a)~%" type))))
       (answer-environments answers))
      (when (and desktop? keyboard)
        ;; The field takes a `keyboard-layout' record, not a string: a bare
        ;; string reads back as the layout the service cannot use (#104).
        ;; The record itself is built by the definition `serialize-answers'
        ;; writes above the declaration: `services' is a thunked field, and
        ;; inside its initializer the record's field names shadow the module
        ;; bindings, so a `(keyboard-layout ...)' constructor call written
        ;; there reads back as a call to the field's own value.
        (format port "          (set-xorg-configuration %gradus-xorg-configuration)~%"))
    (format port "    )~%")
    (format port "    (modify-services ~a~%"
            (cond ((not desktop?) "%base-services")
                  ;; `off' and `once' mean no daemon: %desktop-services
                  ;; provides one unconditionally, and an override cannot
                  ;; express "none" — the written declaration filters the
                  ;; service out of the base list itself, the same list
                  ;; render.scm builds for the same answers.
                  ((not ntp-daemon?)
                   (string-append
                    "(filter (lambda (service)\n"
                    "                                     (not (eq? (service-kind service)\n"
                    "                                               ntp-service-type)))\n"
                    "                             %desktop-services)"))
                  (else "%desktop-services")))
    (format port "      (guix-service-type config =>~%")
    (format port "        (guix-configuration~%")
    (format port "         (inherit config)~%")
    (format port "         (substitute-urls '~s)~%" urls)
    ;; On a desktop the answers' ntp servers, when any are named, become an
    ;; override on the service %desktop-services already provides; a
    ;; headless declaration keeps the plain service above.  The clause
    ;; follows the guix one, matching its paren structure (#105).  Under a
    ;; policy of `off' or `once' the filtered base list has no ntp service
    ;; for a clause to modify, so the clause is omitted with the service:
    ;; naming a service the list does not provide raises.
    (if (and desktop? ntp-daemon?
             (pair? (and=> (assq-ref answers 'ntp) (lambda (ntp)
                                                     (and (pair? ntp)
                                                          (assq-ref ntp 'servers))))))
        (let ((servers (and=> (assq-ref answers 'ntp)
                              (lambda (ntp) (assq-ref ntp 'servers)))))
          ;; Three closes above: the environment field, the
          ;; guix-configuration, and the guix clause — `modify-services'
          ;; stays open for the clause that follows.
          (format port "         (environment '~s)))~%" environment)
          ;; Seven closes: the list, the servers field, the
          ;; ntp-configuration, the clause, `modify-services', `append' and
          ;; `services'; the operating-system is closed by the caller.
          (format port
                  "      (ntp-service-type config =>~%        (ntp-configuration~%         (inherit config)~%         (servers (list~%~{                   (ntp-server (address ~s))~})))))))~%"
                  servers))
        (format port "         (environment '~s))))))~%" environment)))))

(define (emit-mapped-type port type)
  "Write the TYPE of a mapped device as the variable that names it in Guix."
  (format port "      (type ~a))~%"
          (cond ((eq? type luks-device-mapping) "luks-device-mapping")
                ((eq? type lvm-device-mapping) "lvm-device-mapping")
                (else (error "unknown mapped-device type" type)))))

(define (emit-mapped-source port source)
  "Write a mapped-device SOURCE.  A UUID object is not readable when printed
with ~s, so LUKS containers are emitted as `(uuid STRING 'luks)' — the only
form GRUB can unlock by, and the form `crypt-source' produces.

A list of device names is data, not a call: written as `(source (\"/dev/vda2\"))'
the declaration evaluates the string as a procedure and `guix system' refuses
it with \"Wrong type to apply\" — the failure the LVM cell found."
  (cond ((uuid? source)
         (format port "      (source (uuid ~s '~a))~%"
                 (uuid->string source) (uuid-type source)))
        ((list? source)
         (format port "      (source (list ~{~s~^ ~}))~%" source))
        (else
         (format port "      (source ~s)~%" source))))

(define (serialize-answers answers device-map)
  "Return the text of a self-contained operating-system declaration.  Refuse to
write an encrypted declaration whose container UUID is unknown: the result would
carry no `cryptomount' line and the machine could not boot."
  (let* ((answers (expand-package-manifest answers))
         (os (render-answers/devices answers device-map))
         (boot (assq-ref answers 'boot))
         (users (assq-ref answers 'users))
         (mapped (operating-system-mapped-devices os))
         ;; A mapping a file system depends on has to be nameable, so each one
         ;; is bound and the declaration is its body.
         (named (map (lambda (device index)
                       (cons device (string-append "md" (number->string index))))
                     mapped (iota (length mapped)))))
    (when (and (assq-ref (assq-ref answers 'storage) 'encryption)
               (not (crypt-container-known? device-map)))
      (answers-error
       "refusing to write an encrypted declaration without the container's LUKS UUID"))
    (call-with-output-string
     (lambda (port)
       (format port ";;; generated by gradus -- edit the answers file, not this file~%")
       (format port "(use-modules (gnu) (gnu packages linux) (gnu system)~%")
       (format port "             (gnu system file-systems) (gnu system uuid)~%")
       ;; `initrd-modules` below names `base-initrd-modules', and the file has
       ;; to import it: a declaration that cannot read back is one `guix
       ;; system init' refuses before it writes a byte.
       (format port "             (gnu system linux-initrd)~%")
       (format port "             (gnu bootloader) (gnu bootloader grub)~%")
       (format port "             (gnu services) (gnu system keyboard)
             (gnu system mapped-devices)
             (gnu packages)~%")
       (format port "             (gnu services base) (gnu services ssh) (gnu services networking)~%")
       (format port "             (gnu services desktop) (gnu services xorg)~%             (guix gexp))~%~%")
       ;; A desktop with a keyboard needs an `xorg-configuration' record,
       ;; and it has to exist before the declaration: the `services' field
       ;; is a thunked one, and a constructor call written inside it reads
       ;; back with the record's field names in scope, where
       ;; `keyboard-layout' is no longer the constructor (#104).
       (let ((keyboard (assq-ref answers 'keyboard)))
         (when (and (desktop-environment? answers) keyboard)
           (format port "(define %gradus-xorg-configuration~%")
           (format port "  (xorg-configuration (keyboard-layout (keyboard-layout ~s))))~%~%"
                   keyboard)))
       (when (pair? mapped)
         (format port "(let* (~%")
         (for-each
          (lambda (device)
            (format port "  (~a~%" (cdr (assq device named)))
            (format port "   (mapped-device~%")
            (emit-mapped-source port (mapped-device-source device))
            (format port "     (targets '~s)~%"
                    (mapped-device-targets device))
            (emit-mapped-type port (mapped-device-type device))
            (format port "   )~%"))
          mapped)
         (format port "  )~%"))
       (format port "(operating-system~%")
       (format port "  (host-name ~s)~%" (operating-system-host-name os))
       (format port "  (timezone ~s)~%" (operating-system-timezone os))
       (format port "  (locale ~s)~%" (operating-system-locale os))
       (format port "  (kernel ~a)~%" (answer-kernel-symbol answers))
       ;; The store's drivers are stated in the file rather than left implicit.
       ;; The rendered record carries them too (see `boot-initrd-modules'), and
       ;; a file that omitted them would install something other than what was
       ;; reviewed.  With nothing to add the field is left alone, so a
       ;; root-only ext4 declaration reads exactly as it did before.
       ;;
       ;; `%base-initrd-modules' rather than `base-initrd-modules': the latter
       ;; is the current name and the ISO's own guix is older than it, so a
       ;; declaration naming it fails to read with `unbound variable' at
       ;; install time.  The `%' form exists in both.
       (let ((extras (boot-initrd-extras answers)))
         (when (pair? extras)
           (format port "  (initrd-modules (append '~s %base-initrd-modules))~%"
                   extras)))
       (let ((keyboard (assq-ref answers 'keyboard)))
         (when keyboard
           (format port "  (keyboard-layout (keyboard-layout ~s))~%" keyboard)))
       (let ((arguments (selection-kernel-arguments answers)))
         (when (pair? arguments)
           (format port "  (kernel-arguments '~s)~%" arguments)))
       (let ((extra (append (answer-package-names answers)
                            (answer-desktop-package-names answers))))
         (if (null? extra)
             (format port "  (packages %base-packages)~%")
             (format port "  (packages (append (specifications->packages '~s) %base-packages))~%"
                     extra)))
       ;; `none' is a deliberate answer: the existing bootloader is left
       ;; untouched (docs/contract.md, bootloader).  The renderer hands back
       ;; #f for that answer, and asking #f for its targets was the loud
       ;; wrong-type-arg failure this guard replaces.  The field itself cannot
       ;; be omitted — `bootloader' has no default in the operating-system
       ;; record, so a declaration without it does not even load; `#f' is the
       ;; record's way of saying "install nothing", and `guix system init' is
       ;; told the same thing by --no-bootloader (see install-declaration!).
       (let ((config (operating-system-bootloader os)))
         (if (not config)
             (format port "  (bootloader #f)~%")
         (begin
         (format port "  (bootloader~%")
         (format port "   (bootloader-configuration~%")
         (format port "    (bootloader ~a)~%"
                 (let ((loader (bootloader-configuration-bootloader config)))
                   (cond ((eq? loader grub-bootloader) "grub-bootloader")
                         ((eq? loader grub-efi-removable-bootloader)
                          "grub-efi-removable-bootloader")
                         (else "grub-efi-bootloader"))))
         (format port "    (targets '(~a))~%"
                 (string-join
                  (map (lambda (target)
                         ;; A mount-point target only makes sense for EFI; a BIOS
                         ;; bootloader is installed on the storage disk.
                         (format #f "\"~a\""
                                 (if (or (string-prefix? "/dev/" target)
                                         (eq? (assq-ref boot 'bootloader)
                                              'grub-efi))
                                     ;; EFI installs into the mounted ESP, so a
                                     ;; mount point is the correct target there.
                                     target
                                     (assq-ref (assq-ref answers 'storage)
                                               'disk))))
                       (bootloader-configuration-targets
                        (operating-system-bootloader os)))
                  " "))
         (format port "    (timeout ~a)~%" (bootloader-configuration-timeout config))
         (format port "    (default-entry ~a)~%"
                 (bootloader-configuration-default-entry config))
         ;; A headless machine reads the menu and answers the passphrase prompt
         ;; on the serial line, so the terminals have to survive serialisation.
         (let* ((outputs (or (assq-ref boot 'terminal-outputs) '()))
                (inputs (or (assq-ref boot 'terminal-inputs) '()))
                (serial? (or (memq 'serial outputs) (memq 'serial inputs))))
           (when (pair? outputs)
             (format port "    (terminal-outputs '~s)~%" outputs))
           (when (pair? inputs)
             (format port "    (terminal-inputs '~s)~%" inputs))
           (when serial?
             (format port "    (serial-unit ~a)~%"
                     (or (assq-ref boot 'serial-unit) 0))
             (format port "    (serial-speed ~a)~%"
                     (or (assq-ref boot 'serial-speed) 115200))))
         (format port "    ))~%")
           )))
       (format port "  (file-systems~%")
       (format port "   (list~%")
       (for-each (lambda (fs) (emit-file-system port fs named))
                 (operating-system-file-systems os))
       (format port "   ))~%")
       (when (pair? mapped)
         (format port "  (mapped-devices~%")
         (format port "   (list ~a))~%"
                 (string-join (map cdr named) " ")))
       (let ((swaps (operating-system-swap-devices os)))
         (when (pair? swaps)
           (format port "  (swap-devices~%")
           (format port "   (list~%")
           (for-each
            (lambda (swap)
              (format port "    (swap-space~%")
              (format port "      (target (file-system-label ~s)))~%"
                      (file-system-label->string (swap-space-target swap))))
            swaps)
           (format port "   ))~%")))
       (format port "  (users~%")
       (format port "   (list~%")
       (for-each (lambda (user) (emit-user port user)) users)
       (format port "   ))~%")
       (emit-services port answers)
       (format port ")~%")
       ;; close the let* that binds the mappings
       (when (pair? mapped)
         (format port ")~%"))))))

(define (serialize-to-file file answers device-map)
  "Write the declaration for ANSWERS to FILE."
  (call-with-output-file file
    (lambda (port)
      (display (serialize-answers answers device-map) port))))
