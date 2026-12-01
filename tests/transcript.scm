;;; Does the transcript actually reach the file the page polls?
;;; api-progress reads install-log; api-install-run must open it, or the page
;;; shows an empty transcript for the whole install — which is exactly what
;;; happened before this test existed.
(use-modules (srfi srfi-1) (srfi srfi-64) (ice-9 format) (ice-9 rdelim)
             (gradus utils))

(define runner (test-runner-simple))
(test-runner-current runner)

(define temp (string-append (or (getenv "TMPDIR") "/tmp")
                            "/gradus-log-test-" (number->string (getpid))))

(dynamic-wind
  (lambda () #f)
  (lambda ()
    (log-open temp)
    (log-line "==> [1/4] checking the declaration: ~a" "/tmp/config.scm")
    (log-line "==> [3/4] installing the system")

    (let ((text (call-with-input-file temp read-string)))
      (test-assert "the transcript reaches the file"
        (string-contains text "checking the declaration"))
      (test-assert "and every line does, in order"
        (and (< (string-contains text "[1/4]")
                (string-contains text "[3/4]"))))
      (test-assert "the arguments are formatted, not left as ~a"
        (not (string-contains text "~a"))))

    ;; A second run appends: the first run's record must survive.  The first
    ;; port has to be closed first — a second open of a live port is a
    ;; different handle, and the text read here is what the page polls.
    (log-close)
    (log-open temp)
    (log-line "==> [4/4] installed")
    (let ((text (call-with-input-file temp read-string)))
      (test-assert "a second run appends rather than truncating"
        (and (string-contains text "[1/4]")
             (string-contains text "[4/4]")))))
  (lambda ()
    (when (file-exists? temp) (delete-file temp))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
