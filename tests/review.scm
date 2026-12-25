;;; tests/review.scm — the review workflow state machine.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (ice-9 format)
             (ice-9 textual-ports)
             (srfi srfi-1)
             (srfi srfi-64)
             (gradus review)
             (gradus answers)
             (gradus serialize))

(define runner (test-runner-simple))
(test-runner-current runner)

  (define %answers
    '((schema-version . 1)
      (profile . "headless")
      (host-name . "box0")
      (timezone . "UTC")
      (locale . "en_US.utf8")
      (keyboard . "us")
      (storage (mode . simple) (disk . "/dev/vda") (filesystem . "ext4"))
      (boot (bootloader . grub-bios) (timeout . 5))
      (users ((name . "alice") (group . "users")))))

  (define %declaration "/tmp/gradus-review-test.scm")

  (define (slurp path)
    (call-with-input-file path get-string-all))

  (define (summary-ref summary key)
    (let ((cell (assq key summary)))
      (and cell (cdr cell))))

  (define (fresh)
    (serialize-to-file %declaration %answers '())
    (review-attach %answers %declaration '() "/tmp/target"
                   "/tmp/gradus-review-answers.scm"))

  (define (with-answer key value)
    (cons (cons key value)
          (filter (lambda (pair) (not (eq? (car pair) key))) %answers)))

  (test-assert "an initial review is not prepared"
    (not (review-prepared? (review-initial "/tmp/target"
                                           "/tmp/gradus-answers.scm"))))

  (test-equal "an unprepared summary comes from the answers"
    "box0"
    (summary-ref (review-summary (review-initial "/tmp/target"
                                                 "/tmp/gradus-answers.scm")
                                 %answers)
                 'host-name))

  (test-assert "an attached declaration prepares the review"
    (review-prepared? (fresh)))

  (test-assert "a well-formed declaration passes the check"
    (not (review-check (fresh))))

  ;; docs/contract.md §5: saving is how a reviewed configuration leaves the
  ;; installer.  Both files are written, and the declaration is byte-identical
  ;; to the one on the target -- a saved copy that differed would be a second
  ;; truth.
  (test-assert "saving writes the declaration and the answers"
    (let* ((dir (string-append (or (getenv "TMPDIR") "/tmp") "/gradus-save-test"))
           (state (fresh))
           (written (review-save state dir)))
      (and (= 2 (length written))
           (member (string-append dir "/config.scm") written)
           (member (string-append dir "/answers.scm") written)
           (file-exists? (string-append dir "/config.scm"))
           (file-exists? (string-append dir "/answers.scm"))
           ;; byte-identical to what is on disk
           (string=? (slurp (string-append dir "/config.scm"))
                     (slurp %declaration))
           ;; and the answers read back as the ones that produced it
           (equal? (read-answers (string-append dir "/answers.scm"))
                   %answers))))

  (test-assert "saving an unprepared review is refused"
    (catch #t
      (lambda ()
        (review-save (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     "/tmp/gradus-save-none")
        #f)
      (lambda args #t)))

  (test-assert "an unchanged review syncs to itself"
    (let* ((state (fresh))
           (after (review-sync state %answers)))
      (equal? (review-answers after) %answers)))

  (test-equal "a settings change re-renders the declaration"
    "renamed"
    (let ((state (fresh)))
      (review-sync state (with-answer 'host-name "renamed"))
      (summary-ref (declaration-summary %declaration) 'host-name)))

  (test-assert "a storage change un-prepares the review"
    (let ((state (fresh)))
      (not (review-prepared?
            (review-sync state
                         (with-answer 'storage
                                      '((mode . simple)
                                        (disk . "/dev/vdb")
                                        (filesystem . "ext4"))))))))

  (test-assert "a hand-edited declaration is noticed"
    (let ((state (fresh)))
      (call-with-output-file %declaration
        (lambda (port)
          (display (slurp %declaration) port)
          (format port "~%;; hand edit~%")))
      (review-hand-edited? state)))

  (test-equal "the summary after a hand edit reads the file"
    "other"
    (let ((state (fresh)))
      ;; The file now says what an edit made it say; the answers still say
      ;; box0, and the file wins.
      (serialize-to-file %declaration (with-answer 'host-name "other") '())
      (summary-ref (review-summary state %answers) 'host-name)))

  (test-assert "a broken declaration fails the check with a message"
    (let ((state (fresh)))
      (call-with-output-file %declaration
        (lambda (port) (format port "(operating-system~%")))
      (let ((problem (review-check state)))
        (and (string? problem)
             (positive? (string-length problem))))))

  ;; docs/contract.md: the NTP policy is off, once or daemon, and the servers
  ;; are used only when it is daemon.  "on"/"off" hid which of the three was
  ;; chosen and what it would synchronise against.
  (test-equal "the review names the NTP policy and servers"
    "UTC, en_US.utf8, keyboard us, ntp daemon (0.pool.ntp.org, 1.pool.ntp.org)"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . daemon)
                                         (servers . ("0.pool.ntp.org"
                                                     "1.pool.ntp.org")))))
     'system))

  (test-equal "the review says once when the policy is once"
    "UTC, en_US.utf8, keyboard us, ntp once"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . once))))
     'system))

  (test-equal "the review says off when the policy is off"
    "UTC, en_US.utf8, keyboard us, ntp off"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . off))))
     'system))


  ;; The interactive path runs the pre-install script too: the wizard stores
  ;; one, and a script that silently never runs is not a setting the operator
  ;; chose (docs/contract.md, scripts).
  (test-assert "the interactive install runs the pre-install script"
    (let* ((root (string-append (or (getenv "TMPDIR") "/tmp")
                                "/gradus-review-install-"
                                (number->string (getpid))))
           (script (string-append root "/pre.sh"))
           (marker (string-append root "/marker"))
           (utils (resolve-interface '(gradus utils)))
           (real (variable-ref (module-variable utils 'run-command/stream))))
      (variable-set! (module-variable utils 'run-command/stream)
                     (lambda (program . args)
                       ;; `guix system init' is the one command this host
                       ;; cannot run; everything else really runs.
                       (if (and (equal? program "guix") (member "init" args))
                           0
                           (apply real program args))))
      (dynamic-wind
       (lambda ()
         (system* "mkdir" "-p" root)
         (call-with-output-file script
           (lambda (port) (format port "#!/bin/sh\ntouch ~a\n" marker))))
       (lambda ()
         (serialize-to-file %declaration %answers '())
         (review-install
          (review-attach (acons 'scripts `((pre-install . ,script))
                                ;; A scripts section is a schema-2 key: the
                                ;; review validates before running anything.
                                (with-answer 'schema-version 2))
                         %declaration '() root
                         "/tmp/gradus-review-answers.scm"))
         (file-exists? marker))
       (lambda ()
         (variable-set! (module-variable utils 'run-command/stream) real)
         (system* "rm" "-rf" root)))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
