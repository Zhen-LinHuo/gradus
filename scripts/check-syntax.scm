;;; scripts/check-syntax.scm — read every form of each file given.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.
;;;
;;; Guile's own reader is the authority here, on purpose.  A paren counter
;;; cannot see that a string lost its closing quote: it desyncs and reports
;;; the unbalanced paren at the wrong line, which sends the reader hunting
;;; for a bracket that was never the problem.  `read' failing says exactly
;;; where it gave up, and the exception carries the message.

(use-modules (ice-9 rdelim))

(define failures 0)

(define (check path)
  (catch #t
    (lambda ()
      (with-input-from-file path
        (lambda ()
          (let loop ((n 0))
            (if (eof-object? (read))
                (format #t "ok: ~a (~a forms)~%" path n)
                (loop (+ n 1)))))))
    (lambda (key . args)
      (set! failures (+ failures 1))
      (format (current-error-port) "FAIL: ~a~%" path)
      (print-exception (current-error-port) #f key args)
      #f)))

(for-each check (cdr (command-line)))
(exit (if (zero? failures) 0 1))
