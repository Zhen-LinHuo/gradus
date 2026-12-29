;;; gradus/answers.scm — reading and validating the answer file.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus answers)
  #:use-module (ice-9 exceptions)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (gradus fs)
  #:use-module (gradus package-groups)
  #:use-module ((gnu packages) #:select (specification->package+output))
  #:use-module ((guix diagnostics) #:select (guix-warning-port))
  #:use-module (ice-9 regex)
  #:use-module (ice-9 string-fun)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:use-module (srfi srfi-35)
  #:export (read-answers non-empty-string? boot-menu-timeout
            validate-answers
            expand-package-manifest
            answers-error
            answers-error?
            store-file-system
            store-driver-warning
            non-empty-string?
            %known-environments
            %known-keys))

(define %known-keys
  '(schema-version profile locale timezone keyboard ntp host-name root-password
    root-ssh root-ssh-keys proxy source storage assemble boot network users
    software desktop files scripts))

;; The environments the installer offers, matching the official Guix
;; installer's list: four are system services, the rest are package sets.
(define %known-environments
  '(gnome xfce mate plasma icewm openbox awesome i3 ratpoison exwm sway))

(define %required-keys '(schema-version profile storage users))

(define-condition-type &answers-error &error
  answers-error?)

(define (answers-error message)
  ;; `raise' refuses a compound condition in Guile 3: it has to go through
  ;; `raise-exception', or the caller only sees "wrong type" instead of the
  ;; message we took care to write.
  (raise-exception (condition (&answers-error) (&message (message message)))))

(define (read-answers file)
  "Read FILE as a single S-expression and return it.  A missing file or a file
whose first form is not a pair is an answers error."
  (unless (file-exists? file)
    (answers-error (format #f "no such answer file: ~a" file)))
  (let ((value (call-with-input-file file read)))
    (unless (pair? value)
      (answers-error (format #f "~a does not contain an answer form" file)))
    value))

(define (answer-ref alist key)
  (assoc-ref alist key))

(define (non-empty-string? value)
  (and (string? value) (not (string=? value ""))))

(define (check-known-keys answers)
  (for-each
   (lambda (entry)
     (unless (member (car entry) %known-keys)
       (answers-error (format #f "unknown answer key: ~a" (car entry)))))
   answers))

(define (check-required-keys answers)
  (for-each
   (lambda (k)
     (unless (answer-ref answers k)
       (answers-error (format #f "missing required answer key: ~a" k))))
   %required-keys))

(define (check-values answers)
  (let ((version (answer-ref answers 'schema-version)))
    (unless (and (integer? version) (memq version '(1 2)))
      (answers-error
       (format #f "schema-version must be 1 or 2, not ~a" version)))
    (when (and (= version 1) (uses-schema-2? answers))
      (answers-error
       "this answer file uses schema version 2 keys; declare (schema-version . 2)")))
  (unless (member (answer-ref answers 'profile) '("desktop" "headless" "custom"))
    (answers-error (format #f "unknown profile: ~a" (answer-ref answers 'profile))))
  (for-each
   (lambda (name)
     (let ((value (answer-ref answers name)))
       (when value
         (unless (non-empty-string? value)
           (answers-error (format #f "~a must be a non-empty string" name))))))
   '(locale timezone keyboard host-name))
  (let ((users (answer-ref answers 'users)))
    (unless (and (list? users) (not (null? users)))
      (answers-error "users must be a non-empty list")))
  (let ((storage (answer-ref answers 'storage)))
    (unless (and (pair? storage) (answer-ref storage 'disk))
      (answers-error "storage must name a disk"))))

(define %terminals
  '(console serial serial_0 serial_1 serial_2 serial_3
    gfxterm vga_text mda_text morse spkmodem
    at_keyboard usb_keyboard))

(define (boot-menu-timeout boot)
  "Return the GRUB timeout, including the legacy indefinite wait override."
  (if (and boot (assq-ref boot 'stop-at-menu))
      -1
      (or (and boot (assq-ref boot 'timeout)) 5)))

(define (check-boot answers)
  "Refuse terminal and serial settings GRUB could not honour.  A typo here
would leave a headless machine with no console at boot, which is not something
the operator can repair without physical access."
  (let ((boot (answer-ref answers 'boot)))
    (when boot
      (unless (boolean? (assq-ref boot 'stop-at-menu))
        (answers-error "boot.stop-at-menu must be a boolean"))
      (when (assq 'keep-generations boot)
        (format (current-error-port)
                "warning: boot.keep-generations has no effect; no generations will be removed.~%"))
      (let ((entry (assq 'default-entry boot)))
        (when (and entry (not (and (exact-integer? (cdr entry))
                                   (>= (cdr entry) 0))))
          (answers-error "boot.default-entry must be a non-negative integer")))
      (let ((update (assq 'update-nvram boot)))
        (when (and update (not (boolean? (cdr update))))
          (answers-error "boot.update-nvram must be a boolean")))
      (let ((timeout (assq 'timeout boot)))
        (when (and timeout (not (and (exact-integer? (cdr timeout))
                                     (>= (cdr timeout) -1))))
          (answers-error "boot.timeout must be -1 or a non-negative integer")))
      (for-each
       (lambda (key)
         (let ((terminals (answer-ref boot key)))
           (when terminals
             (unless (list? terminals)
               (answers-error (format #f "~a must be a list" key)))
             (for-each (lambda (terminal)
                         (unless (memq terminal %terminals)
                           (answers-error
                            (format #f "unknown terminal in ~a: ~a" key terminal))))
                       terminals))))
       '(terminal-outputs terminal-inputs))
      (for-each
       (lambda (key)
         (let ((value (answer-ref boot key)))
           (when value
             (unless (and (integer? value) (>= value 0))
               (answers-error (format #f "~a must be a non-negative integer" key))))))
       '(serial-unit serial-speed))
      ;; The kernel is emitted by name into the declaration, whose imports
      ;; bind (gnu packages linux) and nothing else that carries kernels
      ;; (docs/contract.md, boot.kernel): a symbol that module does not
      ;; resolve would fail only after the review, after the target had been
      ;; prepared.  Every refusal happens before a disk is written, so the
      ;; check lives here.
      (let ((kernel (answer-ref boot 'kernel)))
        (when kernel
          (unless (symbol? kernel)
            (answers-error
             (format #f "boot.kernel must be a symbol, not ~a" kernel)))
          (unless (false-if-exception
                   (module-variable (resolve-interface '(gnu packages linux))
                                    kernel))
            (answers-error
             (format #f "boot.kernel ~a is not a kernel package the declaration can import"
                     kernel))))))))

(define %source-keys '(channels substitute-services tls-certificates))
(define %substitute-kinds '(official mirror builder))

(define (check-source answers)
  "Reject unknown keys and malformed entries under `source'.  A misspelled
substitute key used to sail through validation and quietly leave the daemon
on its default sources — the silent degradation the contract forbids."
  (let ((source (answer-ref answers 'source)))
    (when source
      (unless (and (list? source) (or (null? source) (pair? (car source))))
        (answers-error "source must be an association list"))
      (for-each
       (lambda (entry)
         (unless (member (car entry) %source-keys)
           (answers-error
            (format #f "unknown source key: ~a (expected one of: ~a)"
                    (car entry)
                    (string-join (map symbol->string %source-keys) ", ")))))
       source)
      (let ((certificates (answer-ref source 'tls-certificates)))
        (when certificates
          (unless (and (list? certificates) (every non-empty-string? certificates))
            (answers-error
             "source.tls-certificates must be a list of file names"))))
      (let ((channels (answer-ref source 'channels)))
        (when channels
          (unless (and (list? channels) (or (null? channels) (pair? (car channels))))
            (answers-error
             "source.channels must be a list of entries"))
          (for-each
           (lambda (entry)
             (unless (and (list? entry) (pair? entry))
               (answers-error "each channel must be an association list"))
             (let ((name (assq-ref entry 'channel))
                   (pin (assq-ref entry 'pin)))
               (unless (non-empty-string? name)
                 (answers-error "a channel needs a non-empty channel name"))
               (when pin
                 (unless (non-empty-string? pin)
                   (answers-error "a channel pin must be a non-empty string"))
                 ;; A commit, not a branch: "the latest" is what a target is
                 ;; supposed to stop chasing, and a branch name would silently
                 ;; re-pin the machine on every future pull.
                 (unless (and (= 40 (string-length pin))
                              (string->number pin 16))
                   (answers-error
                    "a channel pin is a 40-character hex commit, not a branch")))))
           channels)))
      (let ((services (answer-ref source 'substitute-services)))
        (when services
          (unless (and (list? services) (or (null? services) (pair? (car services))))
            (answers-error "substitute-services must be a list of entries"))
          (for-each
           (lambda (service)
             (unless (and (list? service) (pair? service))
               (answers-error "each substitute service must be an association list"))
             (let ((url (assq-ref service 'url))
                   (kind (assq-ref service 'kind))
                   (key (assq-ref service 'key)))
               (unless (non-empty-string? url)
                 (answers-error "a substitute service needs a non-empty url"))
               (when kind
                 (unless (memq kind %substitute-kinds)
                   (answers-error
                    (format #f "unknown substitute kind: ~a (expected one of: ~a)"
                            kind
                            (string-join (map symbol->string %substitute-kinds)
                                         ", ")))))
               ;; docs/contract.md: `mirror' serves official store paths signed
               ;; by their original builders and needs no new key; `builder'
               ;; signs its own artefacts and must carry one, or the target
               ;; would refuse every substitute it serves with no warning.
               (when (and (eq? kind 'builder) (not (non-empty-string? key)))
                 (answers-error
                  "a builder substitute service needs a signing key"))))
           services))))))

(define (check-proxy answers)
  "The proxy is an association list; a bare URL string would make both readers
call `assq-ref' on a string and die during the install."
  (let ((proxy (answer-ref answers 'proxy)))
    (when proxy
      (unless (and (list? proxy) (or (null? proxy) (pair? (car proxy))))
        (answers-error
         "proxy must be an association list with http, https and no-proxy"))
      (for-each
       (lambda (entry)
         (unless (member (car entry) '(http https no-proxy))
           (answers-error (format #f "unknown proxy key: ~a" (car entry)))))
       proxy)
      (for-each
       (lambda (key)
         (let ((value (assq-ref proxy key)))
           (when value
             (if (eq? key 'no-proxy)
                 (unless (and (list? value) (every non-empty-string? value))
                   (answers-error "no-proxy must be a list of host names"))
                 (unless (non-empty-string? value)
                   (answers-error (format #f "proxy ~a must be a string" key)))))))
       '(http https no-proxy)))))

(define (gnu-directory-mount-points storage)
  "The mount points of every partition and data volume carrying the
gnu-directory mark, in declaration order.

The mark sits below the storage section, so the section-level checks cannot
see it; what the mark derives is fixed, which leaves validation only which
entries may carry it."
  (append
   (filter-map (lambda (volume)
                 (and (answer-alist? volume)
                      (assq-ref volume 'gnu-directory)
                      (assq-ref volume 'mount-point)))
               (or (assq-ref storage 'data-volumes) '()))
   (append-map
    (lambda (disk)
      (filter-map (lambda (partition)
                    (and (answer-alist? partition)
                         (assq-ref partition 'gnu-directory)
                         (assq-ref partition 'mount-point)))
                  (or (assq-ref disk 'partitions) '())))
    (or (assq-ref storage 'mounts) '()))))

(define (check-gnu-directory storage)
  "Refuse a gnu-directory mark the derived layout cannot honour.

Three refusals, all of them about which entry may carry the mark rather than
about what it produces: the arrangement is derived, so there is nothing here
for an operator to get wrong beyond choosing the wrong disk.  What can go
wrong is choosing a disk that is not one -- the system's own, or the one that
is already /gnu -- or choosing two of them, where the second bind would win
by list order and say nothing about it."
  (let ((marks (gnu-directory-mount-points storage)))
    (when (> (length marks) 1)
      (answers-error
       "only one partition or data volume may carry gnu-directory: one system has one /gnu"))
    (for-each
     (lambda (mount-point)
       (cond ((string=? mount-point "/gnu")
              (answers-error
               "gnu-directory on a mount point of /gnu: that partition is /gnu already, so there is no subdirectory to bind"))
             ((string=? mount-point "/")
              (answers-error
               "gnu-directory on a mount point of /: gnu/ would land on the system disk, which is the layout this mark exists to avoid"))))
     marks)))

(define (check-storage answers)
  "Refuse storage combinations the installer cannot honour.  The check runs
before anything is written to a disk: finding out after partitioning that the
result would be a plaintext disk or an unbootable declaration is too late."
  (let* ((storage (answer-ref answers 'storage))
         (mode (answer-ref storage 'mode))
         (filesystem (answer-ref storage 'filesystem))
         (encryption (answer-ref storage 'encryption))
         (swap (or (answer-ref storage 'swap-size) 0)))
    (check-gnu-directory storage)
    (when filesystem
      (unless (and (string? filesystem) (fs-lookup filesystem))
        (answers-error
         (format #f "unknown filesystem: ~a (expected one of: ~a)"
                 filesystem (string-join (fs-names) ", ")))))
    (unless (memq mode '(simple lvm))
      (answers-error
       (format #f "storage mode ~a is not implemented; use `simple' or `lvm'"
               mode)))
    (when (and encryption (eq? mode 'lvm))
      (answers-error
       "encryption is not implemented for LVM storage yet; choose `simple' storage or drop the encryption section"))
    (when (and encryption (> swap 0))
      (answers-error
       "an encrypted install cannot use a separate swap partition yet (swap would be plaintext); set swap-size to 0"))
    (when encryption
      (unless (non-empty-string? (answer-ref encryption 'passphrase))
        (answers-error "encrypted storage needs a non-empty passphrase")))))

(define (check-duplicates answers)
  "A repeated top-level key makes the file ambiguous; reject it."
  (let loop ((seen '()) (entries answers))
    (match entries
      (() #t)
      ((((? symbol? k) . _) . rest)
       (when (member k seen)
         (answers-error (format #f "duplicate answer key: ~a" k)))
       (loop (cons k seen) rest))
      (_ (answers-error "the answer form is not an association list")))))

(define (manifest-specifications file)
  "Read FILE as data and check each specification against Guix.  Keep the
original strings, not the names of the packages they currently resolve to."
  (define (refuse reason)
    (answers-error (format #f "software.manifest: ~a" reason)))
  (unless (non-empty-string? file)
    (refuse "Expected a non-empty file name."))
  (let ((specs (read-package-manifest file refuse)))
    ;; Guix reports an unknown package, version or output with `leave',
    ;; which exits.  Turn that into the same answer error as a bad form.
    (for-each
     (lambda (spec)
       (unless (catch 'quit
                 (lambda ()
                   (parameterize ((guix-warning-port (open-output-string)))
                     (specification->package+output spec)))
                 (lambda args #f))
         (refuse (format #f "~a: Cannot resolve package specification ~s."
                         file spec))))
     specs)
    specs))

(define (expand-package-manifest answers)
  "Return ANSWERS with the manifest folded into extra-packages.  The installer
must not reopen a possibly changed file after preparing the target.  The
wizard uses #f for an unselected manifest."
  (let* ((software (assq-ref answers 'software))
         (file (assq-ref software 'manifest)))
    (if file
        (let ((extra (or (assq-ref software 'extra-packages) '())))
          (unless (and (list? extra) (every string? extra))
            (answers-error "software.extra-packages must be a list of strings"))
          (acons 'software
                 (acons 'extra-packages
                        (append extra (manifest-specifications file))
                        (alist-delete 'manifest (alist-delete 'extra-packages software)))
                 (alist-delete 'software answers)))
        answers)))

(define (check-software answers)
  "Refuse software selections the installer cannot carry out: unknown keys,
and package group names the bundled manifests do not define.  A typo in an
unattended file would otherwise silently install nothing extra."
  (let ((software (answer-ref answers 'software)))
    (when software
      (unless (answer-alist? software)
        (answers-error "software must be an association list"))
      (when (> (count (lambda (entry) (eq? (car entry) 'manifest)) software) 1)
        (answers-error "software.manifest may only be specified once."))
      (for-each
       (lambda (entry)
         (unless (member (car entry) '(package-groups extra-packages manifest))
           (answers-error (format #f "unknown software key: ~a" (car entry)))))
       software)
      (let ((groups (assq-ref software 'package-groups)))
        (when groups
          (unless (and (list? groups) (every symbol? groups))
            (answers-error "software.package-groups must be a list of package group names"))
          (for-each
           (lambda (id)
             (unless (memq id (package-group-ids))
               (answers-error
                (format #f "unknown package group: ~a (available: ~a)"
                        id (string-join (map symbol->string (package-group-ids)) ", ")))))
           groups))))))

(define (check-desktop answers)
  "The desktop section names environments the official installer offers, and
the profile agrees with whether any are chosen."
  (let ((desktop (assq-ref answers 'desktop)))
    (when desktop
      (unless (and (list? desktop) (every pair? desktop))
        (answers-error "desktop must be an association list"))
      (let loop ((entries desktop))
        (when (pair? entries)
          (unless (memq (caar entries) '(environments))
            (answers-error (format #f "unknown desktop key: ~a"
                                   (caar entries))))
          (loop (cdr entries))))
      (let ((environments (assq-ref desktop 'environments)))
        (when environments
          (unless (and (list? environments) (every symbol? environments))
            (answers-error
             "desktop.environments must be a list of environment names"))
          (let ((unknown (filter (lambda (name)
                                   (not (memq name %known-environments)))
                                 environments)))
            (when (pair? unknown)
              (answers-error
               (format #f "unknown desktop environment: ~a (available: ~a)"
                       (car unknown)
                       (string-join (map symbol->string
                                         %known-environments)
                                    " "))))))))
    (let ((profile (assq-ref answers 'profile))
          (environments (and (list? desktop)
                             (assq-ref desktop 'environments))))
      (when (and (pair? environments) (equal? profile "headless"))
        (answers-error
         "desktop.environments needs profile desktop or custom, not headless"))
      (when (and (not (pair? environments)) (equal? profile "desktop"))
        (answers-error
         "profile desktop promises a desktop environment; choose one or lower the profile")))))


;;; Schema version 2.  These keys are optional, but a file that uses them has
;;; to say so: the version is what tells an older installer to refuse the file
;;; instead of applying half of it.

(define %v2-top-level '(files scripts root-ssh root-ssh-keys))
(define %v2-source '(tls-certificates))
(define %v2-storage '(table-type options mounts))
(define %v2-network '(address gateway name-servers security ssid eap
                      kind passphrase persist-credentials))

(define (uses-gnu-directory? answers)
  "True when a partition or a data volume carries the gnu-directory mark.

The mark sits below the storage section -- inside a disk's partitions, or in
the data volumes -- so the section-level lists above cannot see it.  It is a
key no released version had, which is what the schema version is for: a file
carrying it declares 2 rather than claiming a shape schema 1 never had."
  (let ((storage (assq-ref answers 'storage)))
    (and (answer-alist? storage)
         (or (any (lambda (volume)
                   (and (answer-alist? volume) (assq-ref volume 'gnu-directory)))
                 (or (assq-ref storage 'data-volumes) '()))
             (any (lambda (disk)
                   (and (answer-alist? disk)
                        (any (lambda (partition)
                              (and (answer-alist? partition)
                                   (assq-ref partition 'gnu-directory)))
                             (or (assq-ref disk 'partitions) '()))))
                 (or (assq-ref storage 'mounts) '()))))))

(define (answer-alist? value)
  "True when VALUE has the shape of an answer section: a list of pairs."
  (and (list? value) (or (null? value) (every pair? value))))

(define (any-v2-section? answers keys section)
  (let ((part (assq-ref answers section)))
    (and (answer-alist? part)
         (any (lambda (key) (assq-ref part key)) keys))))

(define (uses-schema-2? answers)
  "True when ANSWERS carries a key that schema version 1 does not know."
  (or (any (lambda (key) (assq-ref answers key)) %v2-top-level)
      (any-v2-section? answers %v2-source 'source)
      (any-v2-section? answers %v2-storage 'storage)
      (any-v2-section? answers %v2-network 'network)
      (uses-gnu-directory? answers)
      (let ((ntp (assq-ref answers 'ntp)))
        (and ntp (pair? ntp)))))

(define %ntp-policies '(off once daemon))
(define %root-ssh-policies '(disabled key-only password))
(define %table-types '(gpt msdos))

(define (check-ntp answers)
  "The NTP policy is one of three named values, or the schema 1 shorthand of a
boolean.  A fourth policy would install a time service nobody asked for or
silently skip one that was asked for."
  (let ((ntp (assq-ref answers 'ntp)))
    (when (and ntp (not (boolean? ntp)))
      (unless (answer-alist? ntp)
        (answers-error "ntp must be #t, #f or an association list"))
      (for-each
       (lambda (entry)
         (unless (memq (car entry) '(policy servers))
           (answers-error (format #f "unknown ntp key: ~a" (car entry)))))
       ntp)
      (let ((policy (assq-ref ntp 'policy)))
        (when (and policy (not (memq policy %ntp-policies)))
          (answers-error
           (format #f "unknown ntp policy: ~a (expected one of: ~a)"
                   policy
                   (string-join (map symbol->string %ntp-policies) ", ")))))
      (let ((servers (assq-ref ntp 'servers)))
        (when servers
          (unless (and (list? servers) (every non-empty-string? servers))
            (answers-error "ntp servers must be a list of host names")))))))

(define (ipv4-cidr? value)
  "True when VALUE is an IPv4 address in CIDR form, for example
192.0.2.10/24.  An IPv6 literal is accepted without further checking; the
declaration takes the string as given."
  (and (string? value)
       (let ((parts (string-split value #\/)))
         (and (= (length parts) 2)
              (let ((prefix (string->number (cadr parts))))
                (and prefix (integer? prefix) (<= 0 prefix 32)))
              (or (string-contains (car parts) ":")
                  (let ((octets (string-split (car parts) #\.)))
                    (and (= (length octets) 4)
                         (every (lambda (octet)
                                  (let ((n (string->number octet)))
                                    (and n (integer? n) (<= 0 n 255))))
                                octets))))))))

(define (check-network answers)
  "Static addressing needs an address and a gateway; giving either to a DHCP
interface would be a value the declaration cannot express, so it is refused
rather than dropped."
  (let ((network (assq-ref answers 'network)))
    (when network
      (unless (answer-alist? network)
        (answers-error "network must be an association list"))
      (for-each
       (lambda (entry)
         (unless (memq (car entry) %v2-network)
           (answers-error
            (format #f "unknown network key: ~a (expected one of: management, interface, ~a)"
                    (car entry)
                    (string-join (map symbol->string %v2-network) ", ")))))
       (filter (lambda (entry) (not (memq (car entry) '(management interface))))
               network))
      (let* ((management (assq-ref network 'management))
             (address (assq-ref network 'address))
             (gateway (assq-ref network 'gateway))
             (servers (assq-ref network 'name-servers)))
        (when (and management (not (memq management '(dhcp static))))
          (answers-error
           (format #f "unknown network management: ~a (expected dhcp or static)"
                   management)))
        (when (eq? management 'static)
          (unless address
            (answers-error "static networking needs an address in CIDR form"))
          (unless (ipv4-cidr? address)
            (answers-error
             (format #f "network address is not in CIDR form: ~a" address)))
          (unless (and (string? gateway) (non-empty-string? gateway))
            (answers-error "static networking needs a gateway")))
        (when (and (not (eq? management 'static)) (or address gateway))
          (answers-error
           "address and gateway belong to static networking; set (management . static) or drop them"))
        (when servers
          (unless (and (list? servers) (every non-empty-string? servers))
            (answers-error "network name-servers must be a list of host names"))
          ;; dhcpcd-service-type takes no DNS parameter, so on a DHCP
          ;; interface the servers would be read and silently dropped.  The
          ;; operator would install a machine with DNS they did not get.
          (unless (eq? management 'static)
            (answers-error
             "name-servers belong to static networking; dhcp takes DNS from the lease")))
        ;; The interface name is written verbatim into a NetworkManager
        ;; keyfile and onto the wpa_supplicant command line, so it must be
        ;; one the kernel would accept: a non-empty name of at most 15
        ;; characters (IFNAMSIZ - 1) with no whitespace or newline, which
        ;; would otherwise inject a keyfile setting.
        (let ((interface (assq-ref network 'interface)))
          (when (and (assq 'interface network)
                     (not (and (non-empty-string? interface)
                               (<= (string-length interface) 15)
                               (string-every (lambda (c)
                                               (and (> (char->integer c) 32)
                                                    (not (char=? c #\/))
                                                    (not (char=? c #\:))))
                                             interface))))
            (answers-error
             (format #f "network interface is not a valid interface name: ~a"
                     interface))))

        ;; docs/contract.md: kind distinguishes a wired from a wireless
        ;; connection, and a wireless connection that authenticates needs an
        ;; SSID.  The defaults are the ones an answer file written before
        ;; these keys existed already meant.
        (let ((kind (assq-ref network 'kind))
              (security (assq-ref network 'security))
              (ssid (assq-ref network 'ssid))
              (passphrase (assq-ref network 'passphrase))
              (persist (assq-ref network 'persist-credentials))
              (eap (assq-ref network 'eap)))
          (when (and kind (not (memq kind '(ethernet wireless bond bridge))))
            (answers-error
             (format #f "unknown network kind: ~a (expected ethernet, wireless, bond or bridge)"
                     kind)))
          (when (and (assq 'persist-credentials network)
                     (not (boolean? persist)))
            (answers-error "network.persist-credentials must be a boolean"))
          ;; docs/contract.md: NetworkManager reads the keyfile, so persisting
          ;; on a headless target would write a file nothing consumes.  The
          ;; condition is the same one `desktop-environment?' uses — an
          ;; environment choice — because that is what brings NetworkManager.
          (when (and (eq? persist #t)
                     (not (pair? (assq-ref (assq-ref answers 'desktop)
                                           'environments))))
            (answers-error
             "network.persist-credentials needs a desktop environment: NetworkManager is what reads the profile"))
          (when (and security (not (memq security '(none wpa-psk wpa-eap))))
            (answers-error
             (format #f "unknown network security: ~a (expected none, wpa-psk or wpa-eap)"
                     security)))
          ;; A secure wireless connection with no SSID cannot join anything:
          ;; the field is required, not a cosmetic label on the page.
          (when (and (memq security '(wpa-psk wpa-eap))
                     (not (non-empty-string? ssid)))
            (answers-error "wireless security needs an SSID"))
          (when (and (eq? security 'wpa-psk)
                     (not (non-empty-string? passphrase)))
            (answers-error "wpa-psk needs a passphrase"))
          ;; A passphrase with nothing to authenticate is a value the
          ;; declaration cannot express; refuse rather than drop the secret.
          (when (and (non-empty-string? passphrase)
                     (not (eq? security 'wpa-psk)))
            (answers-error
             "network.passphrase belongs to wpa-psk; set (security . wpa-psk) or drop it"))
          (when (eq? security 'wpa-eap)
            (unless (and (list? eap) (pair? eap))
              (answers-error "wpa-eap networking needs an (eap …) section"))
            (let ((method (assq-ref eap 'eap-method))
                  (identity (assq-ref eap 'identity))
                  (certificate (assq-ref eap 'client-certificate)))
              (unless (memq method '(PEAP TTLS TLS PWD))
                (answers-error
                 (format #f "unknown EAP method: ~a (expected PEAP, TTLS, TLS or PWD)"
                         method)))
              (unless (and identity (non-empty-string? identity))
                (answers-error "802.1X needs an identity"))
              (when (and (eq? method 'TLS) (not certificate))
                (answers-error "EAP-TLS needs a client certificate"))
              ;; ca-certificate = #f is a value: the operator chose not to
              ;; verify the server, and the page said what that costs.
              (when (and (assq 'ca-certificate eap)
                         (assq-ref eap 'ca-certificate)
                         (not (non-empty-string?
                               (assq-ref eap 'ca-certificate))))
                (answers-error "the CA certificate must be a file name or #f")))))))))

(define %ssh-key-types
  '("ssh-ed25519" "ssh-rsa" "ssh-dss"
    "ecdsa-sha2-nistp256" "ecdsa-sha2-nistp384" "ecdsa-sha2-nistp521"
    "sk-ssh-ed25519@openssh.com" "sk-ecdsa-sha2-nistp256@openssh.com"))

(define (ssh-public-key? value)
  "True when VALUE has the shape of an OpenSSH public key: a known key type,
a base64 blob, and at most a comment.

An ed25519 blob is a fixed 51-byte structure (the type name and a 32-byte
key), so it is always 68 characters of base64; a blob of any other length
cannot be one, and Guix's authorized-keys builder would fail the install
long after this file was accepted.  No base64 decoder is needed for that, and
Guile ships none.  Other key types vary in length and are checked for shape
only, which is enough to reject a line that is not a key at all."
  (and (string? value)
       (let* ((fields (string-tokenize value))
              (type (and (pair? fields) (car fields)))
              (blob (and (>= (length fields) 2) (cadr fields))))
         (and type blob
              (member type %ssh-key-types)
              (string-every (lambda (c)
                              (or (char-numeric? c)
                                  (char-alphabetic? c)
                                  (memv c '(#\/ #\+ #\=))))
                            blob)
              (if (member type '("ssh-ed25519" "sk-ssh-ed25519@openssh.com"))
                  (= (string-length blob) 68)
                  #t)))))

(define (check-root-access answers)
  "Root may be unreachable over SSH, reachable by key, or reachable by
password.  The key policy needs a key, or the machine is locked out of the
only access path the operator asked for."
  (let ((policy (assq-ref answers 'root-ssh))
        (keys (assq-ref answers 'root-ssh-keys)))
    (when (and policy (not (memq policy %root-ssh-policies)))
      (answers-error
       (format #f "unknown root-ssh policy: ~a (expected one of: ~a)"
               policy
               (string-join (map symbol->string %root-ssh-policies) ", "))))
    (when keys
      (unless (and (list? keys) (every non-empty-string? keys))
        (answers-error "root-ssh-keys must be a list of public keys"))
      ;; A key Guix cannot parse fails much later, inside the
      ;; authorized-keys derivation, with an error that names nothing the
      ;; operator typed.  The shape is cheap to check here.
      (for-each
       (lambda (key)
         (unless (ssh-public-key? key)
           (answers-error
            (format #f "not an OpenSSH public key: ~a" key))))
       keys))
    (when (and (eq? policy 'key-only) (or (null? keys) (not keys)))
      (answers-error
       "root-ssh key-only needs at least one key in root-ssh-keys"))))

(define (check-user-keys answers)
  "Every key a user entry carries must have the shape OpenSSH's
authorized-keys builder accepts.  A key Guix cannot parse fails the install
inside a derivation that names neither the user nor the key; this check runs
at the boundary and names both (#106)."
  (for-each
   (lambda (user)
     (let ((name (assq-ref user 'name))
           (keys (assq-ref user 'ssh-keys)))
       (when keys
         (unless (list? keys)
           (answers-error
            (format #f "the ssh-keys of user ~a must be a list of public keys"
                    name)))
         (for-each
          (lambda (key)
            (unless (ssh-public-key? key)
              (answers-error
               (format #f "not an OpenSSH public key in the row for user ~a: ~a"
                       name key))))
          keys))))
   (or (assq-ref answers 'users) '())))

(define %mount-presets '("/home" "/data" "/gnu"))

(define (absolute-path? value)
  (and (string? value) (string-prefix? "/" value)))

(define (mount-ancestor? ancestor path)
  "True when ANCESTOR is a strict directory ancestor of PATH, so that a
partition mounted at ANCESTOR would hide one declared at PATH."
  (let ((prefix (if (string-suffix? "/" ancestor)
                    ancestor
                    (string-append ancestor "/"))))
    (and (string-prefix? prefix path)
         (not (string=? prefix (string-append path "/"))))))

(define (mount-holds? mount-point path)
  "True when a file system mounted at MOUNT-POINT holds PATH: the mount point
is PATH itself or one of its directory ancestors.  Both are given a trailing
slash before the comparison so the test falls on component boundaries -- /gn
must not pass for an ancestor of /gnu/store, which a bare string prefix would
allow."
  (let ((mount (if (string-suffix? "/" mount-point)
                   mount-point
                   (string-append mount-point "/"))))
    (string-prefix? mount (string-append path "/"))))

(define %store-path "/gnu/store")

(define (store-file-system answers)
  "The (mount-point . type) of the file system that holds the store, as the
storage section declares it.  The longest mount point covering /gnu/store wins,
because that is the file system the initrd has to mount before the store is
reachable; the root file system is the candidate of last resort, since /gnu is
a directory on it unless something else claims the path.  #f when the answers
declare no storage at all.

Subvolumes are candidates of their own: a btrfs subvolume mounted at /gnu holds
the store even though its partition is mounted somewhere else entirely."
  (let ((storage (answer-ref answers 'storage)))
    (and storage
         (let ((candidates
                (append
                 (list (cons "/" (or (answer-ref storage 'filesystem)
                                     (fs-default))))
                 (append-map
                  (lambda (entry)
                    (append-map
                     (lambda (partition)
                       (let ((type (or (answer-ref partition 'filesystem)
                                       (fs-default))))
                         (cons (cons (answer-ref partition 'mount-point) type)
                               (map (lambda (sub)
                                      (cons (answer-ref sub 'mount-point) type))
                                    (or (answer-ref partition 'subvolumes)
                                        '())))))
                     (or (answer-ref entry 'partitions) '())))
                  (or (answer-ref storage 'mounts) '()))
                 (map (lambda (volume)
                        (cons (answer-ref volume 'mount-point)
                              (answer-ref volume 'type)))
                      (or (answer-ref storage 'data-volumes) '())))))
           (let loop ((rest candidates) (best #f))
             (cond ((null? rest) best)
                   ((not (mount-holds? (caar rest) %store-path))
                    (loop (cdr rest) best))
                   ((and best (> (string-length (car best))
                                 (string-length (caar rest))))
                    (loop (cdr rest) best))
                   (else (loop (cdr rest) (car rest)))))))))

(define (store-driver-warning answers)
  "The warning to show when no table names a kernel driver for the file system
holding the store, or #f when one does.  A #f from `fs-driver-modules' means
the initrd would be built with nothing to mount that file system: the machine
would stop with the store unreachable, which no amount of waiting fixes.  This
is a warning rather than a refusal because the operator may know something the
tables do not -- an out-of-tree module from a channel this installer has not
seen -- and taking the choice away would be a worse failure than a slow one."
  (let ((file-system (store-file-system answers)))
    (and file-system
         (not (fs-driver-modules (cdr file-system)))
         (format #f "the store is on ~a at ~a, and no table names a kernel driver for it; the machine will not boot from it"
                 (cdr file-system) (car file-system)))))

(define (check-mounts answers)
  "Every mount point is absolute, unique, and not nested inside another
partition of the same disk.  A duplicate hides the entry it shadows, and a
nested pair cannot both be created: the inner one would live inside the
outer one's file system."
  (let* ((storage (assq-ref answers 'storage))
         (mounts (and storage (assq-ref storage 'mounts))))
    (when mounts
      (unless (list? mounts)
        (answers-error "storage.mounts must be a list"))
      (let loop ((entries mounts) (seen '()))
        (when (pair? entries)
          (let* ((entry (car entries))
                 (device (assq-ref entry 'device))
                 (erase (assq-ref entry 'erase))
                 (table (assq-ref entry 'table-type))
                 (partitions (assq-ref entry 'partitions)))
            (unless (answer-alist? entry)
              (answers-error "each storage.mounts entry must be an association list"))
            (unless (and (string? device) (non-empty-string? device))
              (answers-error "each storage.mounts entry needs a device"))
            (when (and erase (not (boolean? erase)))
              (answers-error
               (format #f "erase for ~a must be #t or #f" device)))
            (when table
              (unless (memq table %table-types)
                (answers-error
                 (format #f "unknown partition table type: ~a (expected gpt or msdos)"
                         table))))
            (unless (and (list? partitions) (not (null? partitions)))
              (answers-error
               (format #f "~a needs at least one partition" device)))
            (let partition-loop ((rest partitions) (paths seen) (disk-paths '()))
              (when (pair? rest)
                (let* ((partition (car rest))
                       (path (assq-ref partition 'mount-point))
                       (size (assq-ref partition 'size))
                       (filesystem (assq-ref partition 'filesystem))
                       (options (assq-ref partition 'options))
                       (subvolumes (assq-ref partition 'subvolumes)))
                  (unless (answer-alist? partition)
                    (answers-error "each partition must be an association list"))
                  (unless (absolute-path? path)
                    (answers-error
                     (format #f "mount point must be an absolute path: ~a" path)))
                  (when (member path '("/" "/boot/efi"))
                    (answers-error
                     (format #f "~a belongs to the system disk; choose it there" path)))
                  (when (member path paths)
                    (answers-error
                     (format #f "mount point declared twice: ~a" path)))
                  (when (any (lambda (other) (mount-ancestor? other path)) disk-paths)
                    (answers-error
                     (format #f "mount point ~a sits inside another partition of the same disk" path)))
                  (when (and size (not (and (integer? size) (>= size 0))))
                    (answers-error
                     (format #f "size of ~a must be a non-negative integer of MiB" path)))
                  (when filesystem
                    (unless (and (string? filesystem) (fs-lookup filesystem))
                      (answers-error
                       (format #f "unknown filesystem for ~a: ~a (expected one of: ~a)"
                               path filesystem (string-join (fs-names) ", "))))
                    (when (and subvolumes (not (string=? filesystem "btrfs")))
                      (answers-error
                       (format #f "subvolumes are a btrfs feature; ~a is ~a"
                               path filesystem))))
                  (when options
                    (unless (string? options)
                      (answers-error
                       (format #f "mount options for ~a must be a string" path))))
                  (when subvolumes
                    (unless (and (list? subvolumes) (every pair? subvolumes))
                      (answers-error
                       (format #f "subvolumes of ~a must be a list of entries" path)))
                    (for-each
                     (lambda (sub)
                       (unless (answer-alist? sub)
                         (answers-error
                          (format #f "each subvolume of ~a must be an alist of name and mount-point"
                                  path)))
                       (let ((name (assq-ref sub 'name))
                             (sub-path (assq-ref sub 'mount-point)))
                         (unless (and (string? name) (non-empty-string? name))
                           (answers-error
                            (format #f "a subvolume of ~a needs a name" path)))
                         (unless (absolute-path? sub-path)
                           (answers-error
                            (format #f "subvolume mount point must be an absolute path: ~a"
                                    sub-path)))
                         (when (member sub-path paths)
                           (answers-error
                            (format #f "mount point declared twice: ~a" sub-path)))))
                     subvolumes))
                  (partition-loop (cdr rest)
                                  (cons path paths)
                                  (cons path disk-paths)))))
            (loop (cdr entries)
                  (append seen
                          (map (lambda (p) (assq-ref p 'mount-point))
                               partitions)))))
        ))))

(define (check-files answers)
  "A file needs a source and an absolute destination; a relative destination
would land inside whatever the working directory happens to be."
  (let ((files (assq-ref answers 'files)))
    (when files
      (unless (and (list? files) (every pair? files))
        (answers-error "files must be a list of entries"))
      (for-each
       (lambda (file)
         (unless (answer-alist? file)
           (answers-error "each files entry must be an association list"))
         (for-each
          (lambda (entry)
            (unless (memq (car entry) '(source destination owner mode))
              (answers-error (format #f "unknown files key: ~a" (car entry)))))
          file)
         (let ((source (assq-ref file 'source))
               (destination (assq-ref file 'destination))
               (mode (assq-ref file 'mode)))
           (unless (and (string? source) (non-empty-string? source))
             (answers-error "each file needs a source"))
           (unless (absolute-path? destination)
             (answers-error
              (format #f "file destination must be an absolute path: ~a" destination)))
           (when mode
             (unless (and (string? mode) (string-match "^[0-7]{3,4}$" mode))
               (answers-error
                (format #f "file mode must be three or four octal digits: ~a" mode))))))
       files))))

(define (check-scripts answers)
  "Scripts are executed, so both are named by path and neither is allowed to
be empty: an empty script is a typo that would otherwise pass silently."
  (let ((scripts (assq-ref answers 'scripts)))
    (when scripts
      (unless (answer-alist? scripts)
        (answers-error "scripts must be an association list"))
      (for-each
       (lambda (entry)
         (unless (memq (car entry) '(pre-install post-install))
           (answers-error (format #f "unknown scripts key: ~a" (car entry)))))
       scripts)
      (for-each
       (lambda (key)
         (let ((value (assq-ref scripts key)))
           (when value
             (unless (and (string? value) (non-empty-string? value))
               (answers-error
                (format #f "scripts.~a must be a non-empty path" key))))))
       '(pre-install post-install)))))

(define (check-storage-mounts answers)
  "The partition table type and the root mount options live beside the root
file system they describe."
  (let* ((storage (assq-ref answers 'storage))
         (table (and storage (assq-ref storage 'table-type)))
         (options (and storage (assq-ref storage 'options))))
    (when table
      (unless (memq table %table-types)
        (answers-error
         (format #f "unknown partition table type: ~a (expected gpt or msdos)"
                 table))))
    (when options
      (unless (string? options)
        (answers-error "storage options must be a string of mount options")))))

(define (check-firmware-and-table answers)
  "Refuse a combination the firmware cannot start.

UEFI firmware reads a FAT EFI System Partition addressed by a GPT entry; a
machine set to grub-efi with an msdos table would install a system that never
boots.  BIOS is happy either way — it reads msdos, and GPT when a BIOS boot
partition carries its core image — so only the UEFI side is refused."
  (let* ((boot (assq-ref answers 'boot))
         (storage (assq-ref answers 'storage))
         (kind (and boot (assq-ref boot 'bootloader)))
         (table (and storage (assq-ref storage 'table-type))))
    (when (and (eq? kind 'grub-efi) table
               (equal? (if (symbol? table) (symbol->string table) table)
                       "msdos"))
      (answers-error
       "UEFI firmware needs a GPT partition table; set table-type to gpt or use grub-bios"))
    ;; An LVM target is prepared with a GPT table: the layout reserves a BIOS
    ;; boot partition or an ESP before the physical volume, and that geometry is
    ;; what the prepare step writes.  Refuse rather than quietly write a table
    ;; the answer did not ask for.
    (when (and (eq? (and storage (assq-ref storage 'mode)) 'lvm)
               table
               (equal? (if (symbol? table) (symbol->string table) table)
                       "msdos"))
      (answers-error
       "an LVM target is prepared with a GPT table; set table-type to gpt"))))

(define (check-store-driver answers)
  "Print, rather than raise, the store driver warning.  The unattended path
never draws the settings screen, so this is where its operator learns the
machine will not boot; raising would be wrong for the operator who knows about
a channel this installer has not seen and means to install anyway."
  (let ((warning (store-driver-warning answers)))
    (when warning
      (format (current-error-port) "warning: ~a~%" warning))))

(define (validate-answers answers)
  "Validate ANSWERS and expand any manifest before disk preparation.
Raise an answers error listing the first problem found."
  (check-duplicates answers)
  (check-known-keys answers)
  (check-required-keys answers)
  (check-values answers)
  (check-storage answers)
  (check-boot answers)
  (check-store-driver answers)
  (check-firmware-and-table answers)
  (check-source answers)
  (check-proxy answers)
  (check-software answers)
  (check-desktop answers)
  (check-ntp answers)
  (check-network answers)
  (check-root-access answers)
  (check-user-keys answers)
  (check-storage-mounts answers)
  (check-mounts answers)
  (check-files answers)
  (check-scripts answers)
  (expand-package-manifest answers))
