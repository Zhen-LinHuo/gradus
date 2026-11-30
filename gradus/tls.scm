;;; gradus/tls.scm — the transport for the LAN listener.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;;; HTTPS for the second machine on the network.  The loopback listener does
;;; not need it — nothing leaves the box — but a LAN listener carries the
;;; pairing code and then the passwords, and both would otherwise travel in
;;; the clear.
;;;
;;; Loaded on demand from (gradus server): this module needs guile-gnutls
;;; and certtool, and the modes that never listen on a LAN should not pay
;;; for either.

(define-module (gradus tls)
  #:use-module (gnutls)
  #:use-module (web request)
  #:use-module (web response)
  #:use-module (web server)
  #:use-module (ice-9 format)
  #:use-module (ice-9 optargs)
  #:use-module (ice-9 popen)
  #:use-module (ice-9 rdelim)
  #:use-module (srfi srfi-9)
  #:use-module (srfi srfi-13)
  #:export (run-tls-server
            tls-server-impl
            generate-certificates!
            certificate-fingerprint))

;;; Certificates.  A machine installing itself cannot depend on a certificate
;;; it does not have yet, so it makes one with certtool — the tool the gnutls
;;; package already ships — and prints the fingerprint for the operator to
;;; hold against the one the browser shows.

(define (certificate-directory)
  (let ((directory (string-append (or (getenv "TMPDIR") "/tmp") "/gradus-web")))
    (unless (file-exists? directory)
      (mkdir directory))
    directory))

(define (generate-certificates!)
  "A certificate and key for this boot.  Made fresh every time: a fingerprint
that never changes is not much of an anchor to hold against."
  (let* ((directory (certificate-directory))
         (key (string-append directory "/key.pem"))
         (certificate (string-append directory "/cert.pem"))
         (template (string-append directory "/template")))
    (call-with-output-file template
      (lambda (port)
        (display "cn = \"gradus\"\ntls_www_server\n" port)))
    (unless (zero? (system* "certtool" "--generate-privkey" "--outfile" key))
      (error "certtool could not make a private key"))
    (unless (zero? (system* "certtool" "--generate-self-signed"
                            "--load-privkey" key
                            "--outfile" certificate
                            "--template" template))
      (error "certtool could not make a certificate"))
    (cons certificate key)))

(define (certificate-fingerprint certificate)
  "The certificate's SHA-256 in the shape a browser shows it, so the two can
be compared by eye."
  (let ((port (open-pipe* OPEN_READ "certtool" "--certificate-info"
                          "--infile" certificate)))
    (let loop ((line (read-line port)))
      (cond ((eof-object? line)
             (close-port port)
             "unknown")
            ((string-contains line "sha256:")
             (let ((tail (substring line
                                    (+ (string-contains line "sha256:") 7))))
               (close-port port)
               (string-trim-both tail)))
            (else (loop (read-line port)))))))

;;; The listener.  One request per connection: an installer does not need
;;; keep-alive badly enough to carry session state over TLS for it.  A failed
;;; handshake is not an error — a plain HTTP client that wanders onto this
;;; port gets nothing, and (web server) turns the exception into a skipped
;;; client.

(define-record-type <tls-server>
  (make-tls-server socket credentials)
  tls-server?
  (socket tls-socket)
  (credentials tls-credentials))

(define* (tls-open #:key (family AF_INET) (host #f)
                   (addr (if host (inet-pton family host) INADDR_ANY))
                   (port 8443)
                   certificate key)
  (let ((credentials (make-certificate-credentials))
        (socket (socket family SOCK_STREAM 0)))
    ;; The files are PEM, which is what certtool wrote.  The CA file is left
    ;; unset on purpose: the certificate is self-signed, so there is no
    ;; authority above it to chain to.
    (set-certificate-credentials-x509-key-files! credentials
                                                 certificate key
                                                 x509-certificate-format/pem)
    (setsockopt socket SOL_SOCKET SO_REUSEADDR 1)
    (bind socket family addr port)
    (listen socket 16)
    (sigaction SIGPIPE SIG_IGN)
    (make-tls-server socket credentials)))

(define (tls-read server)
  (let* ((client (accept (tls-socket server)))
         (session (make-session connection-end/server)))
    ;; GnuTLS refuses a handshake with no priorities set.  NORMAL is what
    ;; browsers negotiate against; the default-priority call alone leaves no
    ;; cipher suites agreed.
    (set-session-priorities! session "NORMAL")
    (set-session-transport-fd! session (fileno (car client)))
    (set-session-credentials! session (tls-credentials server))
    (handshake session)
    (let* ((port (session-record-port session))
           (request (read-request port)))
      (values port request (read-request-body request)))))

(define (tls-write server client response body)
  ;; One request per connection, so the answer goes out and the session
  ;; closes; the browser reconnects for the next one.  The signature matches
  ;; (web server http)'s http-write, which is what write-client drives.
  (let ((written (write-response response client)))
    (when body
      (write-response-body written body))
    (force-output client)
    (close-port client)
    #t))

(define (tls-close server)
  (close-port (tls-socket server)))

(define (tls-server-impl certificate key)
  "The <server-impl> for TLS: the same four hooks the plain http
implementation has, with a handshake where that one has none."
  (make-server-impl 'gradus-tls
                    (lambda* (#:key (host #f) (family AF_INET) (port 8443))
                      (tls-open #:family family #:host host #:port port
                                #:certificate certificate #:key key))
                    tls-read tls-write tls-close))

;;; The entry point.  The handler comes from (gradus server), which owns the
;;; pairing code and the state; this module only supplies the transport.

(define* (run-tls-server handler #:key (host "0.0.0.0") (port 8443))
  "Serve HANDLER over HTTPS on HOST:PORT.  Returns only when the server
stops.  Prints the certificate's fingerprint first: the operator holds it
against the one the browser refuses to trust."
  (let* ((pair (generate-certificates!))
         (certificate (car pair))
         (key (cdr pair)))
    (format #t "certificate SHA-256: ~a~%" (certificate-fingerprint certificate))
    (force-output)
    (run-server handler
                (tls-server-impl certificate key)
                (list #:host host #:port port))))
