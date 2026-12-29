;;; tests/install.scm — the three things the answers add around the install.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (srfi srfi-35)
             (srfi srfi-1)
             (srfi srfi-13)
             (gradus answers)
             (gradus install)
             (guix build utils))

(define runner (test-runner-simple))
(test-runner-current runner)

(define scratch
  (string-append (or (getenv "TMPDIR") "/tmp")
                 "/gradus-install-test-"
                 (number->string (getpid))))

(define (clean-scratch)
  (system* "rm" "-rf" scratch))

(define (write-file path content)
  (system* "mkdir" "-p" (dirname path))
  (call-with-output-file path (lambda (port) (display content port)))
  path)

(define (slurp path)
  (call-with-input-file path
    (lambda (port)
      (let loop ((chars '()))
        (let ((char (read-char port)))
          (if (eof-object? char)
              (list->string (reverse chars))
              (loop (cons char chars))))))))

(clean-scratch)
(system* "mkdir" "-p" scratch)

;; --- files --------------------------------------------------------------

(test-assert "a file is written under the target root"
  (begin
    (install-target-files!
     '((files ((source . "hello")
               (destination . "/etc/example.conf"))))
     scratch)
    (string=? (slurp (string-append scratch "/etc/example.conf")) "hello")))

(test-assert "a missing directory is created for the destination"
  (begin
    (install-target-files!
     '((files ((source . "deep")
               (destination . "/etc/a/b/c.conf"))))
     scratch)
    (file-exists? (string-append scratch "/etc/a/b/c.conf"))))

(test-assert "the mode the answers ask for is applied"
  (begin
    (install-target-files!
     '((files ((source . "x")
               (destination . "/etc/mode.conf")
               (mode . "0600"))))
     scratch)
    (let ((path (string-append scratch "/etc/mode.conf")))
      (and (file-exists? path)
           (= #o600 (logand (stat:mode (stat path)) #o777))))))

(test-assert "an existing file is copied, not quoted as content"
  (let ((source (write-file (string-append scratch "/source.pem")
                            "PEM-CONTENT")))
    (install-target-files!
     `((files ((source . ,source)
               (destination . "/etc/copied.pem"))))
     scratch)
    (string=? (slurp (string-append scratch "/etc/copied.pem"))
              "PEM-CONTENT")))

(test-assert "no files means nothing is written"
  (begin
    (install-target-files! '() scratch)
    (not (file-exists? (string-append scratch "/etc/never.conf")))))

;; --- scripts ------------------------------------------------------------

(test-assert "the pre-install script runs in the live environment"
  (let* ((marker (string-append scratch "/pre.ran"))
         (script (write-file (string-append scratch "/pre.sh")
                             (string-append "touch " marker))))
    (run-pre-install! `((scripts (pre-install . ,script))))
    (file-exists? marker)))

(test-assert "a missing pre-install script stops before anything is written"
  (catch #t
    (lambda ()
      (run-pre-install! '((scripts (pre-install . "/no/such/script.sh"))))
      #f)
    (lambda args #t)))

(test-assert "no scripts means nothing is run"
  (begin (run-pre-install! '()) #t))

(test-assert "a bad manifest is refused before the pre-install script runs"
  (let* ((manifest (string-append scratch "/missing-manifest.scm"))
         (marker (string-append scratch "/pre-before-manifest.ran"))
         (script (write-file (string-append scratch "/pre-before-manifest.sh")
                             (string-append "touch " marker)))
         (answers (assq-set! (read-answers "tests/fixtures/answers.scm")
                             'schema-version 2))
         (with-software
          (acons 'software `((manifest . ,manifest)) answers))
         (with-script
          (acons 'scripts `((pre-install . ,script)) with-software)))
    (let ((hook-ran?
           (begin
             ;; Positive control: prove this exact script would create the
             ;; marker before using its absence as the ordering assertion.
             (run-pre-install! with-script)
             (file-exists? marker))))
      (when (file-exists? marker)
        (delete-file marker))
      (and
       hook-ran?
       (with-exception-handler
        (lambda (problem)
          (and (answers-error? problem)
               (string-contains (condition-message problem) "software.manifest")))
        (lambda ()
          (install-answers/alist with-script "tests/fixtures/answers.scm" scratch)
          #f)
        #:unwind? #t)
       (not (file-exists? marker))))))

(test-assert "installation rejects duplicate manifests before opening either file"
  (let* ((file (string-append scratch "/missing-manifest.scm"))
         (answers (acons 'software `((manifest . ,file) (manifest . ,file))
                         (read-answers "tests/fixtures/answers.scm"))))
    (with-exception-handler
     (lambda (problem)
       (and (answers-error? problem)
            (string-contains (condition-message problem)
                             "software.manifest may only be specified once")))
     (lambda ()
       (install-answers/alist answers "tests/fixtures/answers.scm" scratch)
       #f)
     #:unwind? #t)))

(test-assert "a missing post-install script is refused before the chroot"
  (catch #t
    (lambda ()
      (run-post-install! '((scripts (post-install . "/no/such/script.sh")))
                        scratch)
      #f)
    (lambda args #t)))

(clean-scratch)

;; --- certificate trust -------------------------------------------------

;; The checks here are about concatenation and refusal, not about X.509: the
;; bundle has to hold the host's certificates followed by the operator's, and
;; a source that is not a certificate has to be refused before it is trusted.
(define fake-pem
  (string-append "-----BEGIN CERTIFICATE-----\n"
                 "MIIBfake-for-the-test-only\n"
                 "-----END CERTIFICATE-----\n"))

(define cert-path (write-file (string-append scratch "/site.pem") fake-pem))

(test-assert "a certificate is appended to the host's own"
  (let ((bundle (build-ca-bundle
                 `((source (tls-certificates . (,cert-path))))
                 (string-append scratch "/bundle.crt"))))
    (and bundle
         (let ((contents (slurp bundle)))
           (and (string-contains contents "MIIBfake-for-the-test-only")
                (string-contains contents "-----BEGIN CERTIFICATE"))))))

(test-assert "no certificate in the answers means no bundle is written"
  (let ((path (string-append scratch "/never.crt")))
    (and (not (build-ca-bundle '() path))
         (not (file-exists? path)))))

(test-assert "a source that is not a certificate is refused"
  (let ((not-a-cert (write-file (string-append scratch "/notes.txt")
                                "just a note")))
    (catch #t
      (lambda ()
        (build-ca-bundle `((source (tls-certificates . (,not-a-cert))))
                         (string-append scratch "/bad.crt"))
        #f)
      (lambda args #t))))

(test-assert "the live environment is pointed at the bundle"
  (let ((path (trust-certificates!
               `((source (tls-certificates . (,cert-path)))))))
    (and path
         (string=? (getenv "SSL_CERT_FILE") path)
         (string=? (getenv "GIT_SSL_CAINFO") path)
         (string=? (getenv "CURL_CA_BUNDLE") path))))

;; --- a desktop's static address ----------------------------------------

(define desktop-static
  '((profile . "desktop")
    (desktop (environments . (gnome)))
    (network (management . static) (interface . "eno1")
             (address . "192.0.2.10/24") (gateway . "192.0.2.1")
             (name-servers . ("192.0.2.53" "1.1.1.1")))))

(define keyfile-path
  (string-append scratch "/etc/NetworkManager/system-connections"
                 "/gradus-static.nmconnection"))

(test-assert "a desktop's static address becomes a NetworkManager keyfile"
  (begin
    (install-network-keyfile! desktop-static scratch)
    (and (file-exists? keyfile-path)
         (let ((content (slurp keyfile-path)))
           (and (string-contains content "method=manual")
                (string-contains content "address1=192.0.2.10/24,192.0.2.1")
                (string-contains content "dns=192.0.2.53;1.1.1.1;")
                (string-contains content "interface-name=eno1"))))))

(test-assert "the keyfile has the mode NetworkManager insists on"
  (and (file-exists? keyfile-path)
       (= #o600 (logand (stat:mode (stat keyfile-path)) #o777))))

;; Each negative case gets its own root: the keyfile's path is fixed, so a
;; root that already has one would make the test pass or fail for the wrong
;; reason.
(define (keyfile-under root)
  (string-append root "/etc/NetworkManager/system-connections"
                 "/gradus-static.nmconnection"))

;; --- persisted wireless credentials (C2-2) ------------------------------

(define psk-answers
  '((schema-version . 2)
    (profile . "desktop")
    (desktop (environments . (gnome)))
    (network (management . dhcp) (kind . wireless) (interface . "wlp1s0")
             (security . wpa-psk) (ssid . "ExampleNet")
             (passphrase . "correct horse battery staple")
             (persist-credentials . #t))))

(define psk-keyfile
  (string-append scratch "/etc/NetworkManager/system-connections"
                 "/gradus-network.nmconnection"))

(test-assert "a persisted WPA-PSK connection becomes a wifi keyfile"
  (begin
    (install-network-keyfile! psk-answers scratch)
    (and (file-exists? psk-keyfile)
         (let ((content (slurp psk-keyfile)))
           (and (string-contains content "type=wifi")
                (string-contains content "ssid=ExampleNet")
                (string-contains content "key-mgmt=wpa-psk")
                (string-contains content "psk=correct horse battery staple")
                (string-contains content "method=auto")
                (string-contains content "interface-name=wlp1s0"))))))

(test-assert "the persisted keyfile is root-only as well"
  (and (file-exists? psk-keyfile)
       (= #o600 (logand (stat:mode (stat psk-keyfile)) #o777))))

;; A passphrase the operator did not ask to keep must not reach the target at
;; all: the live session uses it and the file is never written.
(define psk-live-only-answers
  '((schema-version . 2)
    (profile . "desktop")
    (desktop (environments . (gnome)))
    (network (management . dhcp) (kind . wireless) (interface . "wlp1s0")
             (security . wpa-psk) (ssid . "ExampleNet")
             (passphrase . "correct horse battery staple"))))

(test-assert "a live-only passphrase writes nothing into the target"
  (let ((root (string-append scratch "/live-only")))
    (install-network-keyfile! psk-live-only-answers root)
    (not (file-exists? (string-append
                        root "/etc/NetworkManager/system-connections"
                        "/gradus-network.nmconnection")))))

;; An EAP connection persists its password the same way, and carries the
;; method's inner authentication.
(define eap-answers
  '((schema-version . 2)
    (profile . "desktop")
    (desktop (environments . (gnome)))
    (network (management . dhcp) (kind . wireless) (interface . "wlp1s0")
             (security . wpa-eap) (ssid . "CorpWifi")
             (persist-credentials . #t)
             (eap (eap-method . PEAP) (eap-inner . MSCHAPv2)
                  (identity . "alice") (anonymous-identity . "anon@corp")
                  (password . "s3cret") (ca-certificate . #f)))))

(define eap-keyfile
  (string-append scratch "/etc/NetworkManager/system-connections"
                 "/gradus-network.nmconnection"))

(test-assert "a persisted EAP connection carries the 802-1x section"
  (begin
    (install-network-keyfile! eap-answers (string-append scratch "/eap"))
    (let ((content (slurp (string-append scratch "/eap"
                                         "/etc/NetworkManager/system-connections"
                                         "/gradus-network.nmconnection"))))
      (and (string-contains content "key-mgmt=wpa-eap")
           (string-contains content "eap=peap")
           (string-contains content "phase2-auth=mschapv2")
           (string-contains content "identity=alice")
           (string-contains content "anonymous-identity=anon@corp")
           (string-contains content "password=s3cret")
           ;; `#f' is a value: the server is not verified, and the key is
           ;; present but empty rather than left to a system default.
           (string-contains content "ca-cert=\n")))))

;; `key-mgmt' is what keeps a protected network from being read as open:
;; without it NetworkManager defaults to `none', for PSK as for EAP.
(test-assert "a persisted PSK connection states its key management"
  (let ((content (nm-keyfile psk-answers)))
    (and content (string-contains content "key-mgmt=wpa-psk"))))

;; NetworkManager's own verifier rejects a keyfile with no `connection.uuid'
;; ("uuid: property is missing"), so the file would be refused on the target.
(test-assert "a persisted connection names its uuid"
  (let ((content (nm-keyfile psk-answers)))
    (and content (string-contains content "\nuuid="))))

(test-assert "the uuid is the same every time and differs by connection"
  (let ((a (nm-keyfile-uuid psk-answers))
        (b (nm-keyfile-uuid psk-answers))
        (c (nm-keyfile-uuid desktop-static)))
    (and (equal? a b) (not (equal? a c))
         ;; 8-4-4-4-12 hex groups, version 4, variant 8.
         (= 36 (string-length a))
         (char=? #\- (string-ref a 8))
         (char=? #\4 (string-ref a 14))
         (char=? #\8 (string-ref a 19)))))

;; An 802.3 profile without its own [ethernet] section is refused by
;; NetworkManager ("802-3-ethernet: setting required").
(test-assert "a persisted wired connection carries its ethernet section"
  (let ((content (nm-keyfile desktop-static)))
    (and content (string-contains content "[ethernet]"))))

;; `eap-method' is written in capitals in the contract, but a value in another
;; case names the same method; omitting phase2-auth leaves PEAP and TTLS with
;; no inner authentication and NetworkManager refuses the profile.
(test-assert "phase2-auth is written whatever the case of the method"
  (let* ((lower (acons 'network
                       (acons 'eap '((eap-method . peap) (eap-inner . mschapv2)
                                     (identity . "alice") (password . "s3cret")
                                     (ca-certificate . #f))
                              (assq-ref eap-answers 'network))
                       eap-answers))
         (content (nm-keyfile lower)))
    (and content (string-contains content "phase2-auth=mschapv2"))))

;; A value carrying a newline would inject a setting into the keyfile; the
;; file is refused rather than written broken.
(test-assert "a passphrase with a newline is refused, not written"
  (let ((bad (cons (cons 'network
                         '((management . dhcp) (kind . wireless)
                           (interface . "wlp1s0") (security . wpa-psk)
                           (ssid . "ExampleNet")
                           (passphrase . "one\ntwo")
                           (persist-credentials . #t)))
                   (alist-delete 'network psk-answers))))
    (catch #t
      (lambda () (nm-keyfile bad) #f)
      (lambda args #t))))

;; --- live wireless joining (C2-2) --------------------------------------

(test-assert "a WPA-PSK network produces a supplicant configuration"
  (let ((conf (wpa-supplicant-conf psk-answers)))
    (and conf
         (string-contains conf "ssid=\"ExampleNet\"")
         (string-contains conf "key_mgmt=WPA-PSK")
         (string-contains conf "psk=\"correct horse battery staple\""))))

(test-assert "an EAP network carries its identity and never a default CA"
  (let ((conf (wpa-supplicant-conf eap-answers)))
    (and conf
         (string-contains conf "eap=PEAP")
         (string-contains conf "phase2=\"auth=MSCHAPV2\"")
         (string-contains conf "identity=\"alice\"")
         (string-contains conf "anonymous_identity=\"anon@corp\"")
         (string-contains conf "password=\"s3cret\"")
         ;; No CA: the file says the server is not verified instead of
         ;; silently trusting a system default.
         (string-contains conf "the server is not verified"))))

(test-assert "an unsecured or wired connection produces no supplicant file"
  (and (not (wpa-supplicant-conf
             '((network (management . dhcp) (interface . "eno1")))))
       (not (wpa-supplicant-conf
             '((network (management . dhcp) (kind . wireless)
                        (interface . "wlp1s0") (security . none)
                        (ssid . "OpenNet")))))))

;; The secret must reach the supplicant as a file, never as an argument: an
;; argument is visible in `ps' to every user on the live medium.  The real
;; argument list `connect-live-network!' builds is inspected, not a copy of it.
(test-assert "the supplicant takes the secret as a path, not an argument"
  (let* ((conf (wpa-supplicant-conf psk-answers))
         (path "/dev/shm/gradus-secret-test")
         (argv (live-join-command psk-answers path)))
    (and (string-contains conf "correct horse battery staple")
         ;; No argument carries the secret ...
         (not (any (lambda (arg)
                     (string-contains arg "correct horse battery staple"))
                   argv))
         ;; ... and the configuration travels as the path `-c' takes.
         (equal? (list-ref argv 4) "-c")
         (string=? (list-ref argv 5) path)
         (= (length argv) 6))))

(define (no-keyfile root answers)
  (install-network-keyfile! answers root)
  (not (file-exists? (keyfile-under root))))

(test-assert "a desktop on DHCP writes no keyfile"
  (no-keyfile (string-append scratch "/dhcp")
              '((profile . "desktop")
                (desktop (environments . (gnome)))
                (network (management . dhcp) (interface . "eno1")))))

(test-assert "a headless machine on static addressing writes no keyfile"
  (no-keyfile (string-append scratch "/headless")
              '((profile . "headless")
                (network (management . static) (interface . "eno1")
                         (address . "192.0.2.10/24")
                         (gateway . "192.0.2.1")))))

(test-assert "no network section at all writes no keyfile"
  (no-keyfile (string-append scratch "/none") '((profile . "headless"))))

;; --- the channels file the caller reads (#110) ---------------------------

;; The channels live where `guix system reconfigure' reads them from: the
;; caller's ~/.config/guix, root's and every user's.
(define keep-channels-file!
  (@@ (gradus install) keep-channels-file!))

(test-assert "the channels file reaches root's and each user's config (#110)"
  (let* ((root (string-append scratch "/channels"))
         (source (write-file (string-append scratch "/chan.scm")
                             "(cons (channel (name 'gradus)) '())"))
         (kept (string-append root "/etc/gradus/channels.scm"))
         (root-copy (string-append root "/root/.config/guix/channels.scm"))
         (user-copy (string-append root "/home/alice/.config/guix/channels.scm")))
    (keep-channels-file! source root '((users ((name . "alice")))))
    (and (file-exists? kept)
         (file-exists? root-copy)
         (file-exists? user-copy)
         (string=? (slurp kept) (slurp root-copy))
         (string=? (slurp kept) (slurp user-copy))
         ;; The scratch copy the install used is gone once it is kept.
         (not (file-exists? source)))))

(test-assert "an operator's own channels file is left alone (#110)"
  (let* ((root (string-append scratch "/channels-owned"))
         (target (string-append root "/home/alice/.config/guix/channels.scm"))
         (source (write-file (string-append scratch "/chan2.scm")
                             "(cons (channel (name 'other)) '())")))
    (write-file target "(cons (channel (name 'mine)) '())")
    (keep-channels-file! source root '((users ((name . "alice")))))
    (string=? (slurp target) "(cons (channel (name 'mine)) '())")))

;; --- the guix-daemon restart (#112) --------------------------------------

;; The detector is parameterised so a test can answer for both sides
;; without a running shepherd.
(define %herd-program (@@ (gradus install) %herd-program))
(define %shepherd-socket-dir (@@ (gradus install) %shepherd-socket-dir))
(define shepherd-available? (@@ (gradus install) shepherd-available?))

(test-assert "no herd and no socket skips the restart instead of aborting (#112)"
  (parameterize ((%herd-program "gradus-herd-that-does-not-exist")
                 (%shepherd-socket-dir (string-append scratch "/no-shepherd")))
    ;; Before #112 this called `herd' unconditionally and aborted the
    ;; install; reaching this line means it returned instead.
    (restart-guix-daemon '())
    #t))

(test-assert "a herd and a socket mean the restart is worth attempting (#112)"
  (let ((herd (string-append scratch "/fake-herd"))
        (dir (string-append scratch "/run/shepherd")))
    (write-file herd "#!/bin/sh\nexit 0\n")
    (system* "chmod" "700" herd)
    (system* "mkdir" "-p" dir)
    (parameterize ((%herd-program herd) (%shepherd-socket-dir dir))
      (shepherd-available?))))

(test-assert "GRADUS_NO_DAEMON_RESTART short-circuits before detection (#112)"
  (let* ((marker (string-append scratch "/herd.ran"))
         (herd (string-append scratch "/marker-herd"))
         (dir (string-append scratch "/run/shepherd")))
    (write-file herd (string-append "#!/bin/sh\ntouch " marker "\nexit 0\n"))
    (system* "chmod" "700" herd)
    (setenv "GRADUS_NO_DAEMON_RESTART" "1")
    (parameterize ((%herd-program herd) (%shepherd-socket-dir dir))
      (restart-guix-daemon '()))
    (let ((skipped (not (file-exists? marker))))
      (unsetenv "GRADUS_NO_DAEMON_RESTART")
      skipped)))


;; --- the desktop's static address reaches the installed target -----------

;; `install-declaration!' has to carry the keyfile into the target itself:
;; a static address a desktop reviewed but that no declaration carries is
;; lost unless this call writes it.  The stub lets `guix system init' pass
;; and runs everything else for real.
(test-assert "install-declaration! writes the desktop's static keyfile"
  (let* ((utils (resolve-interface '(gradus utils)))
         (real (variable-ref (module-variable utils 'run-command/stream)))
         (root (string-append scratch "/installed"))
         (decl (write-file (string-append scratch "/decl.scm")
                           ";;; a declaration stub")))
    (variable-set! (module-variable utils 'run-command/stream)
                   (lambda (program . args)
                     (if (equal? program "guix")
                         0
                         (apply real program args))))
    (dynamic-wind
     (lambda () #t)
     (lambda ()
       (install-declaration! desktop-static "/dev/null" root decl)
       (file-exists? (keyfile-under root)))
     (lambda ()
       (variable-set! (module-variable utils 'run-command/stream) real)))))


;; --- the mount plan -----------------------------------------------------

;; %base-file-systems carries /gnu/store as a bind of the live store.  The
;; flag says HOW to mount, so a plan that drops it turns the bind into
;; `mount -t none /gnu/store …' -- a request for a file system driver called
;; none.  These assert the argv mount-plan actually builds.
(define (plan-with fs)
  `((file-systems . ,(list fs))))

(define (record-mount-calls thunk)
  "Run THUNK with run-command/stream replaced, returning the argv lists it got."
  (let* ((utils (resolve-interface '(gradus utils)))
         (real (variable-ref (module-variable utils 'run-command/stream)))
         (calls '()))
    (variable-set! (module-variable utils 'run-command/stream)
                   (lambda (program . args)
                     (set! calls (cons (cons program args) calls))
                     0))
    (dynamic-wind
     (lambda () #t)
     thunk
     (lambda ()
       (variable-set! (module-variable utils 'run-command/stream) real)))
    (reverse calls)))

;; The question the earlier tests asked was the wrong one: /gnu/store is a
;; bind of itself with `read-only', which the *running* system wants and an
;; install must not mount.  A real cell proved it: `guix system init' failed
;; with `open-fdes: File exists' because it tried to delete a file from a
;; store mounted read-only.  The line the installer draws is between file
;; systems that hold the target's files and everything else the declaration
;; carries for boot.
(test-assert "a pseudo file system is not mounted into the target"
  (not (mountable-file-system?
        '((mount-point . "/dev/pts") (source . "none") (type . "devpts")))))
(test-assert "the immutable store is not mounted into the target"
  (not (mountable-file-system?
        '((mount-point . "/gnu/store") (source . "/gnu/store")
          (type . "none") (flags read-only bind-mount no-atime)))))
(test-assert "the /gnu partition is mounted into the target"
  (mountable-file-system?
   '((mount-point . "/gnu") (source . "UUID=x") (type . "btrfs"))))
(test-assert "an ordinary root is mounted into the target"
  (mountable-file-system?
   '((mount-point . "/") (source . "/dev/vda1") (type . "ext4"))))

(test-assert "mount-plan skips the immutable store and mounts the /gnu partition"
  (let ((calls
         (record-mount-calls
          (lambda ()
            (mkdir-p "/tmp/gradus-mount-test-root")
            (mount-plan
             `((file-systems
                . (((mount-point . "/gnu") (source . "/dev/vdb1")
                    (type . "btrfs") (options . "compress=zstd") (flags ()))
                   ((mount-point . "/gnu/store") (source . "/gnu/store")
                    (type . "none") (flags read-only bind-mount no-atime)))))
             "/tmp/gradus-mount-test-root")))))
    (and (= 1 (length calls))
         (equal? (car calls)
                 '("mount" "-t" "btrfs" "-o" "compress=zstd" "/dev/vdb1"
                   "/tmp/gradus-mount-test-root/gnu")))))

;; A bind mount the installer really does make keeps its -o bind form.
(test-equal "a bind file system the target needs is mounted with -o bind"
  '("mount" "-t" "none" "-o" "ro,bind,noatime" "/data/home"
    "/tmp/gradus-mount-test-root/home")
  (let ((calls
         (record-mount-calls
          (lambda ()
            (mkdir-p "/tmp/gradus-mount-test-root")
            (mount-plan
             (plan-with '((mount-point . "/home")
                          (source . "/data/home")
                          (type . "none")
                          (options . #f)
                          (flags read-only bind-mount no-atime)))
             "/tmp/gradus-mount-test-root")))))
    (car calls)))

(test-equal "an ordinary file system keeps its type and options"
  '("mount" "-t" "ext4" "-o" "noatime" "/dev/vda1" "/tmp/gradus-mount-test-root")
  (let ((calls
         (record-mount-calls
          (lambda ()
            (mkdir-p "/tmp/gradus-mount-test-root")
            (mount-plan
             (plan-with '((mount-point . "/")
                          (source . "/dev/vda1")
                          (type . "ext4")
                          (options . "noatime")
                          (flags ())))
             "/tmp/gradus-mount-test-root")))))
    (car calls)))

;; The gnu-directory bind's source is spelled the way the initrd sees it:
;; Guix prefixes a bind's target with the initrd root and never its source,
;; so the declaration reads /root/data/gnu -- a path the initrd has and the
;; running system does not.  The installer mounts under the target root
;; instead, so the same entry has to be mounted from where the directory is
;; there, or the bind attaches to nothing and the target has no store.
(test-assert "the gnu-directory bind is mounted from under the target root"
  (let ((calls
         (record-mount-calls
          (lambda ()
            (mkdir-p "/tmp/gradus-mount-test-root")
            (mount-plan
             (plan-with '((mount-point . "/gnu")
                          (source . "/root/data/gnu")
                          (type . "none")
                          (options . #f)
                          (flags bind-mount)))
             "/tmp/gradus-mount-test-root")))))
    (let ((mount (find (lambda (call) (equal? "mount" (car call))) calls)))
      (and mount
           (member "/tmp/gradus-mount-test-root/data/gnu" mount)
           (not (member "/root/data/gnu" mount))))))

;; A fresh partition the operator marks as the home of the /gnu directory is
;; formatted empty: its gnu/ directory does not exist until someone makes it.
;; The bind's target is made by the mkdir above the mount; the bind's source
;; is not the target, and mount(8) attaches a bind to nothing when the source
;; is missing -- so the mount plan makes the source too.
(test-assert "the mount plan makes a bind's source before binding"
  (let* ((root "/tmp/gradus-bind-source-root")
         (source (string-append root "/data/gnu"))
         (calls
          (record-mount-calls
           (lambda ()
             (when (file-exists? root) (delete-file-recursively root))
             (mkdir-p root)
             (mount-plan
              (plan-with '((mount-point . "/gnu")
                           (source . "/root/data/gnu")
                           (type . "none")
                           (options . #f)
                           (flags bind-mount)))
              root)))))
    (file-exists? source)))

;; The bootloader reads the device directly, without the bind, and Guix's GRUB
;; generator strips the /gnu mount point from the kernel path: the file it
;; looks for is /store/... on the device's root.  With the store in the gnu/
;; subdirectory of a partition, that path only exists if the partition's root
;; holds a `store' symlink -- the same one a hand-built machine carries.
(test-assert "the mount plan links store to gnu/store on the marked partition"
  (let* ((root "/tmp/gradus-store-link-root")
         (link (string-append root "/data/store")))
    (when (file-exists? root) (delete-file-recursively root))
    ;; The partition root exists; `gnu/store' does not until init writes it,
    ;; so the link is made dangling -- which is the order the installer runs in.
    (mkdir-p (string-append root "/data"))
    (record-mount-calls
     (lambda ()
       (mount-plan
        (list (cons 'file-systems
                    (list '((mount-point . "/data")
                            (source . "/dev/vdb1")
                            (type . "btrfs")
                            (options . #f)
                            (flags)
                            (may-fail? . #f))
                          '((mount-point . "/gnu")
                            (source . "/dev/vdb1")
                            (type . "btrfs")
                            (options . #f)
                            (flags)
                            (may-fail? . #f))
                          '((mount-point . "/gnu")
                            (source . "/root/data/gnu")
                            (type . "none")
                            (options . #f)
                            (flags bind-mount)
                            (may-fail? . #f)))))
        root)))
    (and (symbolic-link? link)
         (string=? "gnu/store" (readlink link)))))

;; %efivars-file-system carries (mount-may-fail? #t) because a machine booted
;; without EFI runtime has no efivarfs at all.  A cell installed on a BIOS
;; machine failed here: every other file system, /gnu partition included, had
;; mounted, and the installer then abandoned the target over one pseudo file
;; system the kernel cannot offer.  The pseudo file systems are now skipped
;; outright (mountable-file-system?), and the flag still covers a real one the
;; declaration marks as allowed to fail.
(define (mount-plan-with-status plan root status)
  "Run mount-plan with run-command/stream answering STATUS, returning the
condition it raised or #f."
  (let* ((utils (resolve-interface '(gradus utils)))
         (real (variable-ref (module-variable utils 'run-command/stream))))
    (variable-set! (module-variable utils 'run-command/stream)
                   (lambda (program . args) status))
    (dynamic-wind
     (lambda () #t)
     (lambda ()
       (mkdir-p root)
       (catch #t
         (lambda () (mount-plan plan root) #f)
         (lambda (key . args) (cons key args))))
     (lambda ()
       (variable-set! (module-variable utils 'run-command/stream) real)))))

(test-assert "a file system that may fail does not abandon the target"
  (not (mount-plan-with-status
        (plan-with '((mount-point . "/optional")
                     (source . "/dev/vdb1")
                     (type . "btrfs")
                     (options . #f)
                     (flags ())
                     (may-fail? . #t)))
        "/tmp/gradus-mount-test-root" 1)))

(test-assert "a file system that may not fail still stops the install"
  (mount-plan-with-status
   (plan-with '((mount-point . "/")
                (source . "/dev/vda1")
                (type . "ext4")
                (options . #f)
                (flags ())
                (may-fail? . #f)))
   "/tmp/gradus-mount-test-root" 1))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))

;; --- the init command line ----------------------------------------------

;; `bootloader = none' cannot be expressed in the declaration alone: the
;; record needs a bootloader field, and `guix system init' installs one
;; unless it is told not to.  Both halves are asserted here.

(test-assert "a none bootloader makes init carry --no-bootloader"
  (member "--no-bootloader"
          (init-options '((boot (bootloader . none) (timeout . 5))))))

(test-assert "a grub-efi target does not carry --no-bootloader"
  (not (member "--no-bootloader"
               (init-options '((boot (bootloader . grub-efi) (timeout . 5)))))))

(test-assert "the substitute urls still reach init beside the flag"
  (let ((options (init-options
                  '((boot (bootloader . none))
                    (source (substitute-services
                             ((kind . mirror)
                              (url . "https://mirror.example.org"))))))))
    (and (member "--no-bootloader" options)
         (any (lambda (o) (string-prefix? "--substitute-urls=" o)) options))))
