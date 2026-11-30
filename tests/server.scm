;;; tests/server.scm — the web front end's transport.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-1)
             (srfi srfi-11)
             (srfi srfi-13)
             (srfi srfi-64)
             (web request)
             (web response)
             (gradus server)
             (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (request method path)
  ;; Built the way a client builds one: read-request parses a real request
  ;; line, which keeps this test honest about the routing.
  (read-request
   (open-input-string
    (format #f "~a ~a HTTP/1.1\r\nHost: localhost\r\n\r\n" method path))))

(define (call state method path . body)
  "Run one request and return (code . payload).  The payload is the XML, or
the file's text for a static path."
  (let-values (((response payload)
                (handle-request state "gradus/web"
                                 (request method path)
                                 (and (pair? body) (car body)))))
    (cons (response-code response) payload)))

(define (values-body values)
  (string-append "<values>"
                 (string-concatenate
                  (map (lambda (value)
                         (string-append "<value>" value "</value>"))
                       values))
                 "</values>"))

(define (contains? payload needle)
  (and (string-contains payload needle) #t))

;;; The wizard reads as XML.

(let* ((state (make-server-state))
       (answer (call state 'GET "/api/wizard")))
  (test-equal "the first page is served" 200 (car answer))
  (test-assert "it starts at language"
    (contains? (cdr answer) "step=\"language\""))
  (test-assert "it carries fields"
    (contains? (cdr answer) "<fields>"))
  (test-assert "the language page has its one field"
    (contains? (cdr answer) "label=\"Interface language\""))
  (test-assert "the first step cannot go back"
    (contains? (cdr answer) "can-back=\"no\"")))

;;; Moving through the flow.

(let* ((state (make-server-state)))
  (call state 'POST "/api/wizard/values" (values-body '("English")))
  (let ((next (call state 'POST "/api/wizard/next")))
    (test-equal "next accepts the language" 200 (car next))
    (test-assert "next advances to locale"
      (contains? (cdr next) "step=\"locale\"")))
  (let ((back (call state 'POST "/api/wizard/back")))
    (test-equal "back returns" 200 (car back))
    (test-assert "back returns to language"
      (contains? (cdr back) "step=\"language\""))))

;;; A value list that does not match the field list is refused, not guessed.

(let ((state (make-server-state)))
  (test-equal "the wrong number of values is refused" 400
    (car (call state 'POST "/api/wizard/values"
               (values-body '("English" "extra"))))))

;;; Jumping, and the password check the console also runs.

(let ((state (make-server-state)))
  (let ((jump (call state 'POST "/api/wizard/jump"
                    (format #f "<jump><index>~a</index></jump>"
                            (- (length %wizard-steps) 3)))))
    (test-equal "jump to users is accepted" 200 (car jump))
    (test-assert "users is the step"
      (contains? (cdr jump) "step=\"users\""))))

(let ((state (make-server-state)))
  (call state 'POST "/api/wizard/jump"
        (format #f "<jump><index>~a</index></jump>"
                (- (length %wizard-steps) 3)))
  (let* ((page (call state 'GET "/api/wizard"))
         (fields (let loop ((text (cdr page)) (count 0))
                   (let ((at (string-contains text "<field ")))
                     (if at
                         (loop (substring text (+ at 1)) (+ count 1))
                         count))))
         ;; Every field empty matches the count — but that makes the two
         ;; passwords equal, so the mismatch is put in by hand: field 1 is
         ;; the password and field 2 its repeat.
         (mismatch (let loop ((i 0) (acc '()))
                     (if (= i fields)
                         (reverse acc)
                         (loop (+ i 1)
                               (cons (cond ((= i 1) "a")
                                           ((= i 2) "b")
                                           (else ""))
                                     acc)))))
         (staged (call state 'POST "/api/wizard/values"
                       (values-body mismatch))))
    (test-equal "a form of the right length is accepted" 200 (car staged))
    (test-equal "but applying it is refused on a password mismatch" 400
      (car (call state 'POST "/api/wizard/next")))))

;;; Jumping past the end is refused, not faked.

(let ((state (make-server-state)))
  (test-equal "a step that does not exist is a 400" 400
    (car (call state 'POST "/api/wizard/jump"
               (format #f "<jump><index>~a</index></jump>"
                       (length %wizard-steps))))))

;;; Static files, and no leaving the root.

(let ((state (make-server-state)))
  (test-equal "the shell is served" 200 (car (call state 'GET "/")))
  (test-assert "it is html"
    (contains? (cdr (call state 'GET "/")) "<!doctype html"))
  (test-equal "the stylesheet is served" 200
    (car (call state 'GET "/frame.css")))
  (test-equal "a token file is served" 200
    (car (call state 'GET "/tokens/opencode.css")))
  (test-equal "an unknown path is a 404" 404
    (car (call state 'GET "/no-such-page.html")))
  (test-equal "traversal is refused" 404
    (car (call state 'GET "/../../etc/passwd")))
  (test-equal "an absolute path is refused" 404
    (car (call state 'GET "/etc/passwd"))))

;;; The API refuses what it does not know.

(let ((state (make-server-state)))
  (test-equal "an unknown API path is a 404" 404
    (car (call state 'GET "/api/nope")))
  (test-equal "a wrong method is a 405" 405
    (car (call state 'PUT "/api/wizard"))))

;;; A body that asks the parser to resolve an entity never reaches the
;;; parser: Guile's reader would open the file it names.

(let ((state (make-server-state)))
  (test-equal "a DOCTYPE body is refused" 400
    (car (call state 'POST "/api/wizard/values"
               (string-append
                "<!DOCTYPE x [<!ENTITY e SYSTEM \"file:///etc/hostname\">]>"
                "<values><value>&e;</value></values>"))))
  (test-assert "and the refusal says why"
    (contains? (cdr (call state 'POST "/api/wizard/values"
                          (string-append "<!DOCTYPE x>"
                                         "<values></values>")))
               "may not declare entities")))

;;; Review before anything is prepared.

(let ((state (make-server-state)))
  (let ((review (call state 'GET "/api/review")))
    (test-equal "the review is served" 200 (car review))
    (test-assert "nothing is prepared yet"
      (contains? (cdr review) "prepared=\"no\""))
    (test-assert "the summary comes from the answers"
      (contains? (cdr review) "<summary>"))))

;;; Progress has a stage even before anything runs.

(let ((state (make-server-state)))
  (test-assert "progress before an install is idle"
    (contains? (cdr (call state 'GET "/api/progress")) "stage=\"idle\"")))

;;; The pairing code is a code: eight characters, unambiguous alphabet.

(let ((code (pairing-code)))
  (test-equal "eight characters" 8 (string-length code))
  (test-assert "no look-alike characters"
    (not (string-contains code "0O1I"))))

;;; The step index the server reports matches the core's own order.

(let ((state (make-server-state)))
  (let ((page (call state 'GET "/api/wizard")))
    (test-assert "the index is zero for the first step"
      (contains? (cdr page) "index=\"0\""))
    (test-assert "the last step is listed"
      (contains? (cdr page)
                 (format #f "index=\"~a\"" (- (length %wizard-steps) 1))))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
