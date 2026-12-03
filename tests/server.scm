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
             (gradus pages)
             (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (request method path headers)
  ;; Built the way a client builds one: read-request parses a real request
  ;; line, which keeps this test honest about the routing.
  (read-request
   (open-input-string
    (format #f "~a ~a HTTP/1.1\r\nHost: localhost\r\n~a\r\n"
            method path (or headers "")))))

(define (respond handler state method path headers body)
  "One request through HANDLER, returning (code payload headers)."
  (let-values (((response payload)
                (handler state "gradus/web"
                         (request method path headers)
                         body)))
    (list (response-code response) payload (response-headers response))))

(define (call state method path . body)
  "Run one request through the loopback handler: (code . payload)."
  (let ((out (respond handle-request state method path ""
                      (and (pair? body) (car body)))))
    (cons (car out) (cadr out))))

(define (lan state method path headers . body)
  "Run one request through the LAN handler: (code . payload)."
  (let ((out (respond handle-lan state method path headers
                      (and (pair? body) (car body)))))
    (cons (car out) (cadr out))))

(define (lan-full state method path headers . body)
  "The same, keeping the response headers: the pairing exchange answers with
a cookie, and the test has to read it back."
  (respond handle-lan state method path headers
           (and (pair? body) (car body))))

(define (value->xml value)
  "A value as the wire wants it: text for a plain value, <row><cell> for a
table's rows (docs/webui.md, Tables on the wire)."
  (cond ((string? value) value)
        ((list? value)
         (string-concatenate
          (map (lambda (row)
                 (string-append "<row>"
                                (string-concatenate
                                 (map (lambda (cell)
                                        (string-append
                                         "<cell>" (if (string? cell) cell
                                                      (format #f "~a" (or cell "")))
                                         "</cell>"))
                                      row))
                                "</row>"))
               value)))
        (else (format #f "~a" value))))

(define (values-body values)
  (string-append "<values>"
                 (string-concatenate
                  (map (lambda (value)
                         (string-append "<value>" (value->xml value) "</value>"))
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

;; Jumping forward answers pages on the way; a page that needs an answer
;; refuses rather than being skipped (docs/pages.md Rule 3, and page 7's
;; marked connection).  Jumping back never needs an answer.
(let ((state (make-server-state)))
  (let ((forward (call state 'POST "/api/wizard/jump"
                       (format #f "<jump><index>~a</index></jump>"
                               (- (length %wizard-steps) 3)))))
    (test-equal "jumping past an unanswered network page is refused" 409
      (car forward)))
  (let ((down (call state 'POST "/api/wizard/jump" "<jump><index>0</index></jump>")))
    (test-equal "but going back to the first page is allowed" 200 (car down))))

;;; Going down needs no answers; going over Review needs the confirm.

(let ((state (make-server-state)))
  (call state 'POST "/api/wizard/jump" "<jump><index>9</index></jump>")
  (let ((back (call state 'POST "/api/wizard/jump" "<jump><index>2</index></jump>")))
    (test-equal "jumping back from Review is accepted" 200 (car back))
    (test-assert "and lands on Storage"
      (contains? (cdr back) "step=\"storage\""))))

(let ((state (make-server-state)))
  (call state 'POST "/api/wizard/jump" "<jump><index>9</index></jump>")
  (test-equal "jumping over Review without confirming is refused" 409
    (car (call state 'POST "/api/wizard/jump" "<jump><index>10</index></jump>"))))

;;; Progress answers before anything runs, so a page can poll it at once, and
;;; it names the log file it is reading (docs/pages.md, "Progress and the end
;;; of the run").

(let ((state (make-server-state)))
  (let ((progress (call state 'GET "/api/progress")))
    (test-equal "progress answers" 200 (car progress))
    (test-assert "and reports the idle stage before any run"
      (contains? (cdr progress) "stage=\"idle\""))
    (test-assert "and names the log file the page reads"
      (contains? (cdr progress) "log-file=\"/var/log/gradus-install.log\""))
    (test-assert "and carries no error element while nothing has failed"
      (not (contains? (cdr progress) "<error")))))

;; Walk to the users page the way a front end does: read the page, submit its
;; own values, advance.  Pages that need a marked row (network) get one.
(define (walk-to-users state)
  (let loop ((n 0))
    (cond ((>= n 20) state)
          ((eq? (server-state-step state) 'users) state)
          (else
           (let* ((step (server-state-step state))
                  (fields (page-fields step (make-wizard)))
                  ;; Mark the first connection as the management one: the
                  ;; Role cell is column 9, and leaving every row "member"
                  ;; means the page does not advance — which is the documented
                  ;; behaviour, not a failure.
                  ;; Mark the first connection as the management one.  A
                  ;; connection row is its summary cells (interface, kind,
                  ;; method, role) followed by the row page's detail cells,
                  ;; so the role is index 3 — leaving every row "member"
                  ;; means the page does not advance, which is documented.
                  (values (map (lambda (f)
                                 (let ((v (field-value f)))
                                   (if (and (eq? (field-kind f) 'table)
                                            (>= (length (field-columns f)) 4))
                                       (map (lambda (row)
                                              (append (list-head row 3)
                                                      (list "management")
                                                      (list-tail row 4)))
                                            v)
                                       v)))
                               fields)))
             (call state 'POST "/api/wizard/values" (values-body values))
             (call state 'POST "/api/wizard/next" "")
             (loop (+ n 1)))))))

(let ((state (make-server-state)))
  (walk-to-users state)
  (test-equal "the walk reaches the users page" 'users (server-state-step state))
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
    (let ((refused (call state 'POST "/api/wizard/next")))
      (test-equal "but applying it is refused on a password mismatch" 400
        (car refused))
      ;; Regression: the detail used to be the raw condition name
      ;; ("misc-error") because the catch read the first slot, which for
      ;; Guile's misc-error is #f.  The page must explain itself in words.
      (test-assert "and the refusal explains itself in words"
        (let ((payload (cdr refused)))
          (and (string-contains payload "<detail>")
               (not (string-contains payload "misc-error"))))))))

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

;;; Authentication.  webui.md: the loopback listener asks nothing, because a
;;; browser on the machine itself has no network path to attack; the LAN
;;; listener asks for the pairing code printed beside the address and
;;; remembers the answer as a cookie.

(define (cookie-token header)
  "The token inside a Set-Cookie header."
  (let* ((at (string-index header #\=))
         (rest (substring header (+ at 1)))
         (end (or (string-index rest #\;) (string-length rest))))
    (substring rest 0 end)))

(let ((state (make-server-state #:code "K7M2QDXZ")))
  (test-equal "the LAN refuses a request carrying no cookie" 401
    (car (lan state 'GET "/api/wizard" ""))))

(let ((state (make-server-state #:code "K7M2QDXZ")))
  (test-equal "the pairing endpoint itself is open" 200
    (car (lan state 'POST "/api/pair" ""
              "<pair><code>K7M2QDXZ</code></pair>"))))

(let ((state (make-server-state #:code "K7M2QDXZ")))
  (test-equal "a wrong pairing code is refused with the same 401" 401
    (car (lan state 'POST "/api/pair" ""
              "<pair><code>NOPE1234</code></pair>"))))

(let* ((state (make-server-state #:code "K7M2QDXZ"))
       (exchange (lan-full state 'POST "/api/pair" ""
                           "<pair><code>K7M2QDXZ</code></pair>"))
       (cookie (and (= 200 (car exchange))
                    (assoc-ref (caddr exchange) 'set-cookie)))
       (token (and cookie (cookie-token cookie)))
       (admitted (and token
                      (lan state 'GET "/api/wizard"
                           (format #f "Cookie: gradus-session=~a\r\n" token)))))
  (test-assert "the exchange answers with a cookie"
    (and cookie (string-contains cookie "gradus-session=")))
  (test-assert "and its token is not empty"
    (and token (> (string-length token) 8)))
  (test-equal "a request carrying that token is admitted" 200
    (and admitted (car admitted))))

(let ((state (make-server-state #:code "K7M2QDXZ")))
  (test-equal "a plausible but ungranted token is still refused" 401
    (car (lan state 'GET "/api/wizard"
              "Cookie: gradus-session=forgedtoken1234567890\r\n"))))

;;; The loopback handler never asks: no cookie, no code, and it still serves.
(let ((state (make-server-state #:code "K7M2QDXZ")))
  (test-equal "the loopback handler needs no cookie" 200
    (car (call state 'GET "/api/wizard"))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
