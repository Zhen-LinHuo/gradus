;;; Page summaries — the block each page contributes to the settings screen.
;;;
;;; docs/pages.md, "The summary block": the text an operator reads for a
;;; setting is produced by the page that owns it, through one function used by
;;; every front end.  So this lives in the model, not in app.js and not in
;;; tui.scm, and the two front ends cannot disagree about what a setting says.
;;;
;;; Each function takes the answers collected so far and returns a list of
;;; (key . rendered-value) pairs, in the order the page wants them read.

(define-module (gradus summary)
  #:use-module (ice-9 format)
  #:use-module (srfi srfi-1)
  #:use-module (gradus wizard)
  #:use-module (gradus answers)
  #:export (summary-language
            summary-locale
            summary-source
            summary-desktop
            summary-storage
            summary-boot
            summary-software
            summary-network
            summary-users
            summary-files
            summary-scripts
            summary-blocks))

(define (shown value fallback)
  "VALUE as text for a summary, or FALLBACK when it is absent or empty."
  (cond ((not value) fallback)
        ((string? value) (if (string-null? value) fallback value))
        ((symbol? value) (symbol->string value))
        ((list? value) (if (null? value) fallback
                           (string-join (map (lambda (v) (shown v "")) value) " ")))
        (else (format #f "~a" value))))

(define (answers? answers key)
  (and (list? answers) (assq-ref answers key)))

(define (summary-language answers language-index)
  (list (cons "Language" (if (= language-index 0) "中文" "English"))))

(define (summary-locale answers)
  (let ((ntp (answers? answers 'ntp)))
    (list (cons "Keyboard" (shown (answers? answers 'keyboard) "not set"))
          (cons "Timezone" (shown (answers? answers 'timezone) "not set"))
          (cons "Locale" (shown (answers? answers 'locale) "not set"))
          (cons "Time sync"
                (if ntp
                    (let ((policy (assq-ref ntp 'policy))
                          (servers (assq-ref ntp 'servers)))
                      (format #f "~a~@[ · ~a~]"
                              (shown policy "daemon")
                              (and (pair? servers) (string-join servers ", "))))
                    "not set")))))

(define (summary-source answers)
  (let* ((source (answers? answers 'source))
         (services (and source (assq-ref source 'substitute-services)))
         (certs (and source (assq-ref source 'tls-certificates)))
         (proxy (answers? answers 'proxy)))
    (list (cons "Substitutes"
                (if (pair? services)
                    (format #f "~a server~:p" (length services))
                    "official"))
          (cons "Certificates"
                (if (pair? certs)
                    (format #f "~a trusted" (length certs))
                    "system only"))
          (cons "Proxy"
                (cond ((not proxy) "none")
                      ((string? proxy) proxy)
                      ((assq-ref proxy 'http) => (lambda (h) h))
                      (else "none"))))))

(define (summary-desktop answers)
  (let ((envs (and (answers? answers 'desktop)
                   (assq-ref (answers? answers 'desktop) 'environments))))
    (list (cons "Environments"
                (if (pair? envs)
                    (string-join (map (lambda (v) (shown v "")) envs) ", ")
                    "none (headless)")))))

(define (summary-storage answers)
  (let* ((storage (answers? answers 'storage))
         (disk (and storage (assq-ref storage 'disk)))
         (fs (and storage (assq-ref storage 'filesystem)))
         (tab (and storage (assq-ref storage 'table-type)))
         (size (and storage (assq-ref storage 'root-size)))
         (swap (and storage (assq-ref storage 'swap-size)))
         (erase (and storage (assq-ref storage 'erase)))
         ;; The block describes the layout, so the one thing about the layout
         ;; that can silently stop the machine belongs here rather than in the
         ;; boot block: the fix is a different storage answer, and the operator
         ;; should meet it next to the setting they would change.
         (warning (store-driver-warning answers)))
    (append
     (list (cons "Disk" (shown disk "not set"))
           (cons "Root"
                 (format #f "~a~@[ · ~a~]"
                         (shown fs "ext4")
                         (if (and size (number? size) (positive? size))
                             (format #f "~a MiB" size)
                             "rest of disk")))
           (cons "Table" (shown tab "gpt"))
           (cons "Swap" (if (and swap (number? swap) (positive? swap))
                            (format #f "~a MiB" swap)
                            "none"))
           (cons "Erase target" (if erase "yes" "no")))
     (if warning (list (cons "Warning" warning)) '()))))

(define (summary-boot answers)
  (let* ((boot (answers? answers 'boot))
         (kind (and boot (assq-ref boot 'bootloader))))
    (append
     (list (cons "Bootloader" (shown kind "not set"))
           (cons "Kernel" (shown (and boot (assq-ref boot 'kernel)) "linux-libre"))
           (cons "Menu timeout"
                 (let ((seconds (boot-menu-timeout boot)))
                   (if (= seconds -1) "Wait indefinitely"
                       (format #f "~a s" seconds)))))
     ;; A system with no bootloader does not start on its own.  The operator
     ;; confirms the settings screen, so the warning belongs there and not only
     ;; in a transcript (docs/testing.md, T8).
     (if (eq? kind 'none)
         (list (cons "Warning"
                     "no bootloader: the machine will not boot unaided"))
         '()))))

(define (summary-software answers)
  (let* ((software (answers? answers 'software))
         (groups (and software (assq-ref software 'package-groups)))
         (extra (and software (assq-ref software 'extra-packages))))
    (list (cons "Profile" (shown (answers? answers 'profile) "headless"))
          (cons "Package groups"
                (if (pair? groups) (string-join (map (lambda (v) (shown v "")) groups) ", ") "none"))
          (cons "Extra packages"
                (if (pair? extra) (format #f "~a" (length extra)) "none")))))

(define (summary-network answers)
  (let* ((network (answers? answers 'network))
         (management (and network (assq-ref network 'management)))
         (interface (and network (assq-ref network 'interface)))
         (address (and network (assq-ref network 'address)))
         (security (and network (assq-ref network 'security)))
         (kind (and network (assq-ref network 'kind)))
         (ssid (and network (assq-ref network 'ssid)))
         (persist (and network (assq-ref network 'persist-credentials))))
    (list (cons "Host name" (shown (answers? answers 'host-name) "not set"))
          (cons "Interface" (shown interface "not set"))
          (cons "Kind" (if kind (symbol->string kind) "ethernet"))
          (cons "Addressing"
                (if (eq? management 'static)
                    (shown address "static")
                    "DHCP"))
          (cons "Network" (if ssid (shown ssid "not set") "not set"))
          (cons "Security" (if security (shown security "none") "none"))
          ;; The policy is shown; the secret itself is never shown
          ;; (docs/contract.md).
          (cons "Remember credentials"
                (if persist "yes (target keyfile)" "no (live session only)")))))

(define (summary-users answers)
  (let* ((users (answers? answers 'users))
         (first (and (pair? users) (car users)))
         (root-ssh (answers? answers 'root-ssh))
         (keys (answers? answers 'root-ssh-keys)))
    (list (cons "Administrator" (shown (and first (assq-ref first 'name)) "not set"))
          (cons "Root over SSH" (shown root-ssh "disabled"))
          (cons "Authorised keys"
                (if (pair? keys) (format #f "~a" (length keys)) "none")))))

(define (summary-files answers)
  "The files that will be placed in the target, one row per file.  The desti-
nation is the identity; the source is where the content comes from.  Both are
shown, because a file whose destination the operator cannot see is a file they
cannot consent to.

The mode, when given, is shown as it will be applied: octal, three or four
digits."
  (let ((files (answers? answers 'files)))
    (if (and files (list? files) (pair? files))
        (map (lambda (file)
               (let ((destination (assq-ref file 'destination))
                     (source (assq-ref file 'source))
                     (owner (assq-ref file 'owner))
                     (mode (assq-ref file 'mode)))
                 (cons (shown destination "?")
                       (string-append (shown source "?")
                                      (if owner (string-append " · " owner) "")
                                      (if mode (string-append " · " mode) "")))))
             files)
        (list (cons "Files" "none")))))

(define (summary-scripts answers)
  "The pre- and post-install scripts, each with the path that will run.
A script that will run is a script the operator must be able to see before
pressing Install, so an absent one says so rather than staying silent."
  (let ((scripts (answers? answers 'scripts)))
    (list (cons "Pre-install"
                (shown (and scripts (assq-ref scripts 'pre-install)) "none"))
          (cons "Post-install"
                (shown (and scripts (assq-ref scripts 'post-install)) "none")))))

(define (summary-blocks answers language-index)
  "Every block the settings screen shows, in the order it shows them.
Each is (heading page rows), where PAGE is the step a front end jumps to and
the empty string means the block is not openable."
  (list (list "Localisation" "locale" (summary-locale answers))
        (list "Source" "source" (summary-source answers))
        (list "Desktop" "desktop" (summary-desktop answers))
        (list "Storage" "storage" (summary-storage answers))
        (list "Boot" "boot" (summary-boot answers))
        (list "Software" "software" (summary-software answers))
        (list "Network" "network" (summary-network answers))
        (list "Users" "users" (summary-users answers))
        ;; docs/pages.md, "The settings screen": these two are edited from
        ;; there rather than on a page of their own, because they are not
        ;; decisions about the machine's shape.  The empty page name says
        ;; exactly that -- there is nowhere to jump to.
        (list "Additional files" "" (summary-files answers))
        (list "Scripts" "" (summary-scripts answers))))
