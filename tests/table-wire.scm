;;; Is a table rendered as a table on the wire?
;;; The shape is docs/webui.md's "Tables on the wire": columns, actions, rows.
(use-modules (srfi srfi-1) (srfi srfi-64) (ice-9 format)
             (sxml simple)
             (gradus pages) (gradus server))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (contains? text needle)
  (and (string? text) (string-contains text needle)))

(define (wire field)
  (call-with-output-string
    (lambda (port) (sxml->xml (field->sexp field) port))))

(let* ((table (make-table "Substitutes"
                          (list (list "Name" 'text)
                                (list "Kind" 'menu '("official" "mirror")))
                          '(add remove up down)
                          '(("sjtu" "mirror") ("local" "mirror"))))
       (xml (wire table)))
  (test-assert "a table travels as kind=table" (contains? xml "kind=\"table\""))
  (test-assert "with its first column" (contains? xml "name=\"Name\""))
  (test-assert "and the menu column's options" (contains? xml "<option>mirror</option>"))
  (test-assert "actions the page allows" (contains? xml "<action>add</action>"))
  (test-assert "every action is named" (contains? xml "<action>down</action>"))
  (test-assert "rows in order: first" (contains? xml "<cell>sjtu</cell>"))
  (test-assert "rows in order: last" (contains? xml "<cell>local</cell>"))
  (test-assert "and no value attribute, because the rows are the value"
    (not (contains? xml "value=\"")))
  (test-assert "row order survives: sjtu precedes local"
    (< (string-contains xml "sjtu") (string-contains xml "local"))))

;; A summary table: same element, no actions, so a front end offers no buttons.
(let* ((summary (make-table "Mount table"
                            (list (list "Mount point" 'text))
                            '()
                            '(("/" "/dev/vda2"))))
       (xml (wire summary)))
  (test-assert "a summary table has an empty actions element"
    (contains? xml "<actions"))
  (test-assert "and carries no action" (not (contains? xml "<action>"))))

;; A plain field still renders exactly as before.
(let ((xml (wire (make-field "Host name" 'text "gradus" '()))))
  (test-assert "a text field keeps its value attribute" (contains? xml "value=\"gradus\""))
  (test-assert "and has no columns" (not (contains? xml "<column"))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
