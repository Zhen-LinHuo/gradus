;;; Walk every page with its own defaults (as the web path does) and validate
;;; the resulting answers against the contract.  A shape the console gets
;;; right and the web gets wrong shows up here, not at the Confirm button.
(use-modules (srfi srfi-1) (srfi srfi-64) (ice-9 format)
             (gradus pages) (gradus wizard) (gradus answers))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (walk)
  "Page-apply every step in order with the values its own page emits, as the
web front end does, and return the final wizard."
  (let loop ((w (make-wizard)) (n 0))
    (if (>= n 14)
        w
        (let* ((step (wizard-step w))
               (fields (page-fields step w)))
          ;; A page whose fields are all summaries and actions collects
          ;; nothing: the settings screen is one, and so is install.
          (if (or (null? fields)
                  (every (lambda (f) (memq (field-kind f) '(summary action section)))
                         fields))
              (loop (wizard-next w) (+ n 1))
              (let ((values (map (lambda (f)
                                   (let ((v (field-value f)))
                                     (if (eq? (field-kind f) 'table)
                                         ;; mark one row as management
                                         (map (lambda (row)
                                                (if (>= (length row) 4)
                                                    (append (list-head row 3)
                                                            (list "management")
                                                            (list-tail row 4))
                                                    row))
                                              v)
                                         v)))
                                 fields)))
                (loop (page-apply step w values) (+ n 1))))))))

(let* ((w (walk))
       (answers (with-defaults (wizard-answers w))))
  (test-equal "the walk reaches the end" 'install (wizard-step w))
  ;; check-answers is the contract's own validator: every page's web shape
  ;; must satisfy it, or the install would refuse after Confirm.
  (let ((refusal
         (catch #t
           (lambda () (validate-answers answers) #f)
           (lambda (key . args) (cons key args)))))
    (test-assert "and the answers pass the contract's validator"
      (not refusal))
    (when refusal
      (format (current-error-port) "validator refused: ~s~%" refusal))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
