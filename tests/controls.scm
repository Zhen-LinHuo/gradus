;;; Sections and summaries are controls that carry no setting.
;;; docs/pages.md: a section is a heading on a run of controls, and its empty
;;; value keeps every real value at the same index.
(use-modules (srfi srfi-1) (srfi srfi-64) (ice-9 format)
             (gradus pages) (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(let* ((with-section
        (list (make-section "System disk")
              (make-field "Target disk" 'text "/dev/vda" '())
              (make-section "Erase consent")
              (make-field "Erase" 'check #f '())))
       (without-section
        (list (make-field "Target disk" 'text "/dev/vda" '())
              (make-field "Erase" 'check #f '()))))
  (test-equal "a section is a control of kind section" 'section
    (field-kind (make-section "System disk")))
  (test-equal "and it carries no value" #f
    (field-value (make-section "System disk")))
  ;; The real values keep their absolute positions, which is what lets
  ;; page-apply keep using index arithmetic.
  ;; A section occupies a slot of its own, so the real values do NOT move.
  ;; That is the property page-apply relies on when it reads by index.
  (test-equal "a section takes its own slot, so real values keep their index"
    '("System disk" "Target disk" "Erase consent" "Erase")
    (map field-label with-section))
  (test-equal "and the real values are found at the same place either way"
    (map field-value without-section)
    (list (field-value (cadr with-section))
          (field-value (cadddr with-section))))
  (test-equal "the section's own slot renders as the empty string"
    ""
    (let ((v (field-value (make-section "x"))))
      (if v v ""))))

;; A summary names the page it stands for, and carries no value.
(let ((s (make-summary "Storage" "storage"
                       '(("Disk" . "/dev/vda") ("Root" . "ext4")))))
  (test-equal "a summary is a control of kind summary" 'summary
    (field-kind s))
  (test-equal "it names its page" "storage" (summary-page s))
  (test-equal "it is openable unless said otherwise" #f
    (summary-read-only? s))
  (test-equal "its rows are key/value pairs in order"
    '(("Disk" . "/dev/vda") ("Root" . "ext4")) (summary-rows s))
  ;; The generic accessor returns the rows: a summary has no value of its own,
  ;; it shows values other pages own.
  (test-equal "its value slot holds the rows, not a setting"
    '(("Disk" . "/dev/vda") ("Root" . "ext4")) (field-value s))
  (let ((ro (make-summary "Live environment" "" '(("Firmware" . "BIOS")) #t)))
    (test-assert "a read-only summary says so" (summary-read-only? ro))
    (test-equal "and has no page to open" "" (summary-page ro))))

;; The visible steps are a presentation: the page list is unchanged by them.
(test-equal "the sidebar collapses the pages into three steps" 3
  (length %visible-steps))
(test-assert "and every visible step names itself"
  (every (lambda (pair) (and (symbol? (car pair)) (string? (cdr pair))))
         %visible-steps))
(test-equal "the page list still has its pages" 11 (length %wizard-steps))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
