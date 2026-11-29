;;; tests/install.scm — the three things the answers add around the install.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (gradus install))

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


(exit (if (zero? (test-runner-fail-count runner)) 0 1))
