;; Generate a substitute signing key pair into a directory of our choosing.
;;
;; `guix archive --generate-key` insists on /etc/guix and refuses when the
;; machine already has a key there, which every build host does.  `guix publish`
;; takes --private-key/--public-key, so the pair only has to be produced
;; somewhere writable: this writes the two canonical sexps it expects.
(use-modules (gcrypt pk-crypto)
             (srfi srfi-1)
             (ice-9 match)
             (ice-9 string-fun))

(define (main args)
  (match args
    ((_ directory)
     (let* ((pair (generate-key (string->canonical-sexp
                                 "(genkey (ecc (curve Ed25519) (flags eddsa)))")))
            (public (find-sexp-token pair 'public-key))
            (secret (find-sexp-token pair 'private-key)))
       ;; `generate' tags the key with (flags eddsa); Guix's own keys carry no
       ;; such token, and a key that keeps it imports but fails to sign
       ;; ("gcrypt: Invalid object").  Both files are written without it.
       (define (write-without-flags path sexp)
         (let* ((text (canonical-sexp->string sexp))
                (clean (string-join
                        (remove (lambda (line)
                                  (string-contains line "(flags eddsa)"))
                                (string-split text #\newline))
                        "\n")))
           (call-with-output-file path
             (lambda (port) (display clean port)))))
       (write-without-flags (string-append directory "/cache-key.sec") secret)
       (write-without-flags (string-append directory "/cache-key.pub") public)
       (format (current-error-port) "key pair written to ~a~%" directory)))
    (_ (error "usage: make-cache-key.scm DIRECTORY"))))

(main (command-line))
