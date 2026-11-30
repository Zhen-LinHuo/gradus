;;; tests/tls.scm — the LAN listener's transport, as webui.md describes it.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-1)
             (srfi srfi-11)
             (srfi srfi-64)
             (ice-9 format)
             (ice-9 threads)
             (web request)
             (web response)
             (web server)
             (web uri)
             (rnrs bytevectors)
             (gnutls)
             (gradus tls))

(define runner (test-runner-simple))
(test-runner-current runner)

;;; "certtool makes a self-signed certificate and key when the servers start,
;;; in a fresh temporary directory."

(let* ((pair (generate-certificates!))
       (certificate (car pair))
       (key (cdr pair)))
  (test-assert "a certificate exists after generation"
    (file-exists? certificate))
  (test-assert "and so does its private key"
    (file-exists? key))

;;; "the console prints the certificate's SHA-256 … the same shape, so the
;;; two can be compared by eye."

  (let ((fingerprint (certificate-fingerprint certificate)))
    (test-equal "the fingerprint is 64 hex characters" 64
      (string-length fingerprint))
    (test-assert "and they are all hex digits"
      (every (lambda (c)
               (or (char-numeric? c)
                   (memv c '(#\a #\b #\c #\d #\e #\f))))
             (string->list fingerprint)))))

;;; "The LAN listener is HTTPS."  The whole point, so the test opens a real
;;; socket, runs a real handshake and reads a real response — through the
;;; same four hooks run-server would drive.

(define %test-port 18443)

(define (run-client result)
  ;; Its own thread: connect and handshake while the server thread accepts,
  ;; then send a request and read the answer back through the record port.
  (catch #t
    (lambda ()
      (let* ((socket (socket PF_INET SOCK_STREAM 0))
             (session (make-session connection-end/client)))
        ;; Both ends need priorities before they will negotiate; gnutls
        ;; refuses a handshake otherwise, and the server would then wait
        ;; forever for a client that never speaks.
        (set-session-priorities! session "NORMAL")
        ;; A client without credentials cannot pick a cipher suite: the
        ;; credential is what carries the authentication method.  This one is
        ;; empty — the walk checks the fingerprint itself, and a browser
        ;; brings its own trust store.
        (set-session-credentials! session (make-certificate-credentials))
        (connect socket AF_INET (inet-pton AF_INET "127.0.0.1") %test-port)
        (set-session-transport-fd! session (fileno socket))
        (handshake session)
        (let ((port (session-record-port session)))
          (display (string-append "GET /api/wizard HTTP/1.1\r\n"
                                  "Host: localhost\r\n"
                                  "\r\n")
                   port)
          (force-output port)
          (vector-set! result 0 (response-code (read-response port)))
          (close-port port)
          (close-port socket))))
    (lambda (key . args)
      (vector-set! result 0 (list 'failed key args)))))

(let* ((pair (generate-certificates!))
       (impl (tls-server-impl (car pair) (cdr pair)))
       (result (make-vector 1 'not-answered))
       (server #f))
  (catch #t
    (lambda ()
      (set! server (open-server impl (list #:port %test-port
                                           #:host "127.0.0.1")))
      (let ((client (call-with-new-thread
                     (lambda () (run-client result)))))
        (let-values (((client-port request body)
                      (read-client impl server)))
          (test-assert "the handshake yields a request"
            (and client-port request))
          (test-equal "and it is the one the client sent" "/api/wizard"
            (uri-path (request-uri request)))
          (write-client impl server client-port
                        (build-response #:code 200)
                        (string->utf8 "<wizard/>")))
        (join-thread client))
      (test-equal "the client reads 200 over TLS" 200
        (vector-ref result 0))
      (close-server impl server))
    (lambda (key . args)
      (test-assert (format #f "the TLS exchange failed: ~s ~s" key args)
        #f))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
