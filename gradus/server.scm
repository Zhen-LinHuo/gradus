;;; gradus/server.scm — the web front end's server side.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;;; The server is a transport for the state machine, not a second
;;; implementation of it.  It renders what `page-fields' returns, posts what
;;; `page-apply' consumes, and holds no business rule of its own: an invalid
;;; answer comes back as the same condition the console reports, and the
;;; installation is the same `guix system init'.
;;;
;;; The wire format is XML, because the core's own language is Guile and a
;;; browser cannot read S-expressions.  SXML is the closest thing S-expressions
;;; have to a serialisation: `sxml->string' and `xml->sxml' convert between
;;; them with no shape of their own, so what travels is the same tree the core
;;; already holds — no key renaming, no list-versus-object ambiguity, nothing
;;; invented for the journey.
;;;
;;; Only the loopback listener exists so far.  A LAN listener has to be HTTPS
;;; — cleartext would carry the pairing code and the password down the same
;;; wire — so it arrives with TLS rather than before it.

(define-module (gradus server)
  #:use-module (gradus answers)
  #:use-module (gradus install)
  #:use-module (gradus pages)
  #:use-module (gradus render)
  #:use-module (gradus review)
  #:use-module (gradus utils)
  #:use-module (gradus wizard)
  #:use-module (ice-9 format)
  #:use-module (ice-9 match)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 textual-ports)
  #:use-module (ice-9 threads)
  #:use-module ((rnrs io ports) #:select (set-port-position!))
  #:use-module (rnrs bytevectors)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-13)
  #:use-module (srfi srfi-35)
  #:use-module (sxml simple)
  #:use-module (web request)
  #:use-module (web response)
  #:use-module (web server)
  #:use-module (web uri)
  #:export (make-server-state
            server-state-step
            field->sexp
            handle-request
            handle-lan
            run-web
            pairing-code))

;;; State.  A vector rather than a record: the four slots are mutated as the
;;; operator moves, and a vector's setters cannot be forgotten the way a
;;; record type's mutability can.

(define %state-wizard 0)
(define %state-values 1)
(define %state-review 2)
(define %state-install 3)
(define %state-code 4)
(define %state-sessions 5)

(define* (make-server-state #:key (code (pairing-code)))
  "A fresh wizard, a pairing CODE for this boot, and no sessions yet.  The
code is injected by the tests so they can assert the exchange without
guessing what a random code happened to be."
  (vector (make-wizard) '() #f #f code '()))

(define (server-state-wizard state) (vector-ref state %state-wizard))
(define (server-state-values state) (vector-ref state %state-values))
(define (server-state-review state) (vector-ref state %state-review))
(define (server-state-install state) (vector-ref state %state-install))
(define (server-state-code state) (vector-ref state %state-code))
(define (server-state-sessions state) (vector-ref state %state-sessions))

(define (server-state-wizard-set! state value)
  (vector-set! state %state-wizard value))
(define (server-state-values-set! state value)
  (vector-set! state %state-values value))
(define (server-state-review-set! state value)
  (vector-set! state %state-review value))
(define (server-state-install-set! state value)
  (vector-set! state %state-install value))

(define (server-state-step state)
  (wizard-step (server-state-wizard state)))

;;; A code for one boot: short enough to type, long enough that guessing it
;;; across a network is not a plan.

;;; Guile's `random` starts every process from the same fixed seed, so the
;;; sequence below would repeat across boots: the pairing code would be the
;;; same on every install, and a session token guessable.  Seed from the
;;; platform once, before anything asks for a number.
(set! *random-state* (random-state-from-platform))

(define (pairing-code)
  (let ((alphabet "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"))
    (list->string
     (map (lambda (ignored)
            (string-ref alphabet (random (string-length alphabet))))
          (iota 8)))))

          ;;; Pairing.  The loopback listener never asks — a browser on the machine
          ;;; itself has no network path to attack.  The LAN listener asks once, for
          ;;; the code printed beside the address, and remembers who answered.

          (define (session-token)
          "A token for one browser: long enough that guessing it across the network
          is not a plan."
          (let ((alphabet "abcdefghijklmnopqrstuvwxyz0123456789"))
          (list->string
          (map (lambda (ignored)
           (string-ref alphabet (random (string-length alphabet))))
          (iota 32)))))

          (define (cookie-value request name)
          "The value of NAME in the request's cookie, or #f.  Guile may hand the
          header over as text or as an alist, so both are read."
          (let ((header (assoc-ref (request-headers request) 'cookie)))
          (cond ((not header) #f)
          ((string? header)
          (find (lambda (part)
                  (string-prefix? (string-append name "=") part))
                (map string-trim-both (string-split header #\;))))
          ((pair? header) (assoc-ref header (string->symbol name)))
          (else #f))))

          (define (session-cookie request)
          "The session token this request carries, or #f."
          (let ((raw (cookie-value request "gradus-session")))
          (and raw
          (let ((at (string-index raw #\=)))
          (if at (substring raw (+ at 1)) raw)))))

          (define (authorized? state request)
          (let ((token (session-cookie request)))
          (and token (member token (server-state-sessions state)))))

          (define (api-pair state body)
          "The exchange itself: the right code earns a token, the wrong one is
          refused with the same 401 an unpaired request gets."
          (let ((code (sexp-text (read-xml body) 'code)))
          (if (and code (string=? code (server-state-code state)))
          (let ((token (session-token)))
          (vector-set! state %state-sessions
                      (cons token (server-state-sessions state)))
          (values (build-response
                  #:code 200
                  #:headers
                  `((content-type . (application/xml (charset . "utf-8")))
                    (set-cookie . ,(format #f "gradus-session=~a; Path=/; HttpOnly"
                                           token))))
                 (sxml->string '(status (@ (ok "yes"))))))
          (error-body 401 "wrong pairing code"))))

          (define (handle-lan state root request body)
          "The LAN listener's handler.  /api/pair is open — it is how you get in —
          and everything else needs the cookie that exchange produced."
          (if (string=? (uri-path (request-uri request)) "/api/pair")
          (api-pair state body)
          (if (authorized? state request)
          (handle-request state root request body)
          (error-body 401 "the pairing code is required"))))

          ;;; XML out.  Every value that reaches the wire is text: symbols are the
;;; answer file's vocabulary and are written as the words they read as.

(define (text-of value)
  (cond ((boolean? value) (if value "yes" "no"))
        ((or (string? value) (number? value)) (format #f "~a" value))
        ((symbol? value) (symbol->string value))
        ((null? value) "")
        ((pair? value) (string-join (map text-of value) " "))
        ((not value) "no")
        (else (format #f "~a" value))))

(define (xml-response code sexp)
  (values (build-response
           #:code code
           #:headers `((content-type . (application/xml (charset . "utf-8")))))
          (call-with-output-string
           (lambda (port) (sxml->xml sexp port)))))

(define (xml-body sexp)
  (xml-response 200 sexp))

(define (error-body code message . extra)
  (xml-response code
                `(error (@ (code ,(number->string code)))
                        (message ,message)
                        ,@(map (lambda (entry)
                                 (list (car entry) (cdr entry)))
                               extra))))

;;; XML in.

(define (body-text body)
  "The request body as a string, or #f when there is none.  The http server
hands over a bytevector, and a streamed body arrives as a port."
  (cond ((not body) #f)
        ((bytevector? body) (utf8->string body))
        ((string? body) body)
        ((port? body) (get-string-all body))
        (else #f)))

(define (declares-entities? text)
  "Whether TEXT asks the parser to resolve an entity.  Guile's parser does
resolve them, which is exactly why a request never gets the chance: an
external entity names a file on this machine."
  (string-contains-ci text "<!DOCTYPE"))

(define (read-xml body)
  "The request body as SXML with the *TOP* marker removed, or '().  A body
that declares entities never reaches here: handle-request refuses it first."
  (let ((text (body-text body)))
    (if (not text)
        '()
        (let ((parsed (xml->sxml text)))
          (if (and (pair? parsed) (eq? (car parsed) '*TOP*))
              (cadr parsed)
              parsed)))))

(define (sexp-children sexp tag)
  "Every child of SEXP named TAG."
  (filter (lambda (child) (and (pair? child) (eq? (car child) tag)))
          (if (pair? sexp) (cdr sexp) '())))

(define (sexp-text sexp tag)
  "The text of SEXP's first TAG child, or #f."
  (let ((child (and (pair? sexp) (car (sexp-children sexp tag)))))
    (and child
         (let ((rest (cdr child)))
           (and (pair? rest) (string? (car rest)) (car rest))))))

(define (sexp-values sexp tag)
  "The value of every TAG child, in order — the shape a field list arrives
in.  A plain value is its text; a table value is a list of rows, each a list
of cell texts, because a table's rows *are* its value (docs/pages.md)."
  (map (lambda (child)
         (let* ((rest (cdr child))
                (text (if (and (pair? rest) (string? (car rest))) (car rest) ""))
                (rows (filter (lambda (node)
                                (and (pair? node) (eq? (car node) 'row)))
                              (if (pair? rest) rest '()))))
           (if (null? rows)
               text
               (map (lambda (row)
                      (map (lambda (cell)
                             (let ((inside (cdr cell)))
                               (if (and (pair? inside) (string? (car inside)))
                                   (car inside)
                                   "")))
                           (filter (lambda (node)
                                     (and (pair? node) (eq? (car node) 'cell)))
                                   (cdr row))))
                    rows))))
       (sexp-children sexp tag)))

(define (sexp-number sexp tag fallback)
  (let ((text (sexp-text sexp tag)))
    (if (and text (string->number text))
        (string->number text)
        fallback)))

;;; Fields on the wire.  The order is the order `page-fields' produced and
;;; the order the values arrive in — see gradus/pages.scm.

(define (column->sexp column)
  "One table column: (name kind [options]).  A menu column names its options
the same way a field does."
  (match column
    ((name kind) `(column (@ (name ,(text-of name)) (kind ,(symbol->string kind)))))
    ((name kind options)
     `(column (@ (name ,(text-of name)) (kind ,(symbol->string kind)))
              ,@(map (lambda (option) `(option ,(text-of option))) options)))))

(define (table->sexp field)
  "A table on the wire: its columns, the actions the page allows, and its rows
in order.  A summary table simply has no <actions>."
  `(field (@ (label ,(field-label field))
             (kind "table"))
          ,@(map column->sexp (field-columns field))
          ;; The row's own page collects these (docs/pages.md, "Tables").
          ;; A table without them collects everything in its columns.
          ,@(if (pair? (field-detail field))
                `((detail ,@(map column->sexp (field-detail field))))
                '())
          (actions ,@(map (lambda (action)
                            `(action ,(symbol->string action)))
                          (field-actions field)))
          ,@(map (lambda (row)
                   `(row ,@(map (lambda (cell) `(cell ,(text-of cell))) row)))
                 (or (field-value field) '()))))

(define (summary->sexp field)
  "A summary block on the settings screen (docs/webui.md, \"The settings
screen on the wire\").  It carries no value: its rows are a rendering of
answers other pages own, and its `page` is what a front end jumps to."
  `(field (@ (label ,(field-label field))
             (kind "summary")
             (page ,(summary-page field))
             (read_only ,(if (summary-read-only? field) "yes" "no")))
          ,@(map (lambda (row)
                   `(row (@ (key ,(text-of (car row))))
                         (value ,(text-of (cdr row)))))
                 (summary-rows field))))

(define (field->sexp field)
  (case (field-kind field)
    ((table) (table->sexp field))
    ((summary) (summary->sexp field))
    ((section)
     ;; A section carries no setting: its value is its heading, and it must
     ;; render as empty rather than as text-of's "no".
     `(field (@ (label ,(field-label field))
                (kind "section")
                (value ""))))
    (else
     `(field (@ (label ,(field-label field))
                (kind ,(symbol->string (field-kind field)))
                (value ,(text-of (field-value field))))
             ,@(map (lambda (option) `(option ,(text-of option)))
                    (field-options field))))))

(define (step-of-page page)
  "Which visible step PAGE belongs to (docs/pages.md, \"Steps and pages\").
The settings screen collapses the eight editing pages into one step; install
and language are steps of their own."
  (cond ((eq? page 'language) 'language)
        ((eq? page 'install) 'install)
        ((eq? page 'review) 'settings)
        (else 'settings)))

(define (visible-step-index step)
  "The position of STEP in %visible-steps, for a front end that indexes them."
  (or (list-index (lambda (pair) (eq? (car pair) step)) %visible-steps) 0))

(define (page->sexp state)
  (let* ((wizard (server-state-wizard state))
         (step (wizard-step wizard))
         (fields (page-fields step wizard))
         (staged (server-state-values state))
         (values (if (null? staged) (map field-value fields) staged))
         (visible (map field-with-value fields values))
         (index (or (list-index (lambda (s) (eq? s step)) %wizard-steps) 0))
         (current-visible (step-of-page step)))
    `(wizard
      (@ (step ,(symbol->string step))
         (index ,(number->string index))
         (language ,(number->string (wizard-language wizard)))
         ;; The sidebar shows steps, not pages: three, with the eight editing
         ;; pages collapsed into Installation Settings.  Each step carries the
         ;; page index a front end jumps to, so a click still lands on a page.
         (visible-index ,(number->string (visible-step-index current-visible)))
         (can-back ,(if (eq? step (car %wizard-steps)) "no" "yes"))
         (can-next ,(if (page-actions? step) "no" "yes")))
      (title ,(page-title step))
      (intro ,(page-intro step))
      (steps ,@(map (lambda (position pair)
                      (let ((name (car pair))
                            (title (cdr pair)))
                        `(step (@ (name ,(symbol->string name))
                                  ;; The page a click lands on: a step is a
                                  ;; presentation, and jumping to it means
                                  ;; jumping to the page it opens.
                                  (index ,(number->string
                                           (case name
                                             ((language) 0)
                                             ((settings)
                                              (or (list-index
                                                   (lambda (s) (eq? s 'review))
                                                   %wizard-steps)
                                                  0))
                                             (else
                                              (or (list-index
                                                   (lambda (s) (eq? s 'install))
                                                   %wizard-steps)
                                                  0)))))
                                  (title ,title)
                                  (current ,(if (eq? name current-visible)
                                                "yes" "no"))))))
                    (iota (length %visible-steps)) %visible-steps))
      (pages ,@(map (lambda (position page-name)
                      `(page (@ (name ,(symbol->string page-name))
                                (index ,(number->string position))
                                (title ,(page-title page-name))
                                (step ,(symbol->string (step-of-page page-name)))
                                (current ,(if (eq? page-name step) "yes" "no")))))
                   (iota (length %wizard-steps)) %wizard-steps))
      (fields ,@(map field->sexp visible)))))

;;; Static files.  The browser's own assets are served from the same
;;; directory the installer embeds, so what is deployed is what was reviewed.

(define (content-type path)
  "The header's value as Guile wants it: a media type, with its parameters as
pairs — not a string that has to be parsed again."
  (cond ((string-suffix? ".html" path) '(text/html (charset . "utf-8")))
        ((string-suffix? ".css" path) '(text/css (charset . "utf-8")))
        ((string-suffix? ".js" path) '(application/javascript (charset . "utf-8")))
        ((string-suffix? ".svg" path) 'image/svg+xml)
        ((string-suffix? ".png" path) 'image/png)
        (else 'application/octet-stream)))

(define (path-traversal? path)
  "Refuse a path that leaves the web root.  The root is fixed, so '..' and
an absolute path are both the answer being no."
  (or (string-contains path "..")
      (string-prefix? "/" path)))

(define (serve-static root path)
  (let ((relative (if (string-prefix? "/" path) (substring path 1) path)))
    (if (path-traversal? relative)
        (error-body 404 "not found")
        (let ((full (string-append root "/"
                                   (if (or (string-null? relative)
                                           (string-suffix? "/" relative))
                                       "index.html"
                                       relative))))
          (if (and (file-exists? full) (not (file-is-directory? full)))
              (values (build-response
                       #:code 200
                       #:headers `((content-type . ,(content-type full))))
                      (call-with-input-file full get-string-all))
              (error-body 404 "not found"))))))

;;; The API.

(define (api-wizard state)
  (xml-body (page->sexp state)))

(define (api-values state body)
  (let* ((request (read-xml body))
         (values (sexp-values request 'value))
         (step (server-state-step state))
         (fields (page-fields step (server-state-wizard state))))
    (if (= (length values) (length fields))
        (begin
          (server-state-values-set! state values)
          (xml-body '(status (@ (ok "yes")))))
        (error-body 400 "the field list and the value list disagree"))))

(define (condition-text key args)
  "The words a human would read from a condition, falling back to its key.
Guile's error carries (#f FORMAT (PARAMETERS ...) ...): the message is
FORMAT applied to PARAMETERS, and taking FORMAT alone is how a bare ~A ~S
reaches the screen.  A raised SRFI-35 condition keeps its message as a
field, so both shapes are unwrapped here — no front end should have to."
  (or (and (eq? key 'misc-error)
           (let ((format-string (and (> (length args) 1) (list-ref args 1)))
                 (parameters (and (> (length args) 2) (list-ref args 2))))
             (and (string? format-string) (list? parameters)
                  (catch #t
                    (lambda () (apply format #f format-string parameters))
                    (lambda _ #f)))))
      (let loop ((args args))
        (cond ((null? args)
               (if (symbol? key) (symbol->string key) (format #f "~a" key)))
              ((string? (car args)) (car args))
              ;; A raised SRFI-35 condition carries its message as a field,
              ;; and asking for it raises when there is none — hence the guard.
              ((and (car args) (condition? (car args)))
               (or (catch #t
                     (lambda () (condition-message (car args)))
                     (lambda _ #f))
                   (loop (cdr args))))
              (else (loop (cdr args)))))))

(define (api-next state)
  (let ((step (server-state-step state)))
    (catch #t
      (lambda ()
        (let ((wizard (page-apply step
                                  (server-state-wizard state)
                                  (server-state-values state))))
          (server-state-wizard-set! state wizard)
          (server-state-values-set! state '())
          (xml-body (page->sexp state))))
      (lambda (key . args)
        (error-body 400 "refused"
                    (cons 'detail (condition-text key args)))))))

(define (api-back state)
  (server-state-wizard-set! state (wizard-back (server-state-wizard state)))
  (server-state-values-set! state '())
  (xml-body (page->sexp state)))

(define (api-jump state body)
  (let* ((request (read-xml body))
         (index (sexp-number request 'index -1))
         (target (and (< -1 index (length %wizard-steps))
                      (list-ref %wizard-steps index))))
    (if (not target)
        (error-body 400 "no such step")
        (let* ((current (server-state-wizard state))
               (here (list-index (lambda (s) (eq? s (wizard-step current)))
                                 %wizard-steps)))
          (if (< index here)
              ;; Going down needs no answers, and walking forward from here
              ;; could never reach a step that is behind us — that walk used
              ;; to spin for ever, taking the whole single-threaded server
              ;; with it.
              (let walk ((w current))
                (if (eq? (wizard-step w) target)
                    (begin
                      (server-state-wizard-set! state w)
                      (server-state-values-set! state '())
                      (xml-body (page->sexp state)))
                    (walk (wizard-back w))))
              ;; The settings screen is reachable from anywhere: it is the
              ;; proposal, and a proposal one must answer eight pages to see
              ;; is not a proposal (docs/pages.md, "Steps and pages").
              (if (eq? target 'review)
                  (begin
                    (server-state-wizard-set!
                     state (list (wizard-answers current) 'review
                                 (wizard-language current)))
                    (server-state-values-set! state '())
                    (xml-body (page->sexp state)))
              (let loop ((current current))
                (cond ((eq? (wizard-step current) target)
                       (server-state-wizard-set! state current)
                       (server-state-values-set! state '())
                       (xml-body (page->sexp state)))
                      (else
                       (let* ((step (wizard-step current))
                              (applied (catch #t
                                         (lambda ()
                                           (page-apply step current
                                                       (map field-value
                                                            (page-fields step current))))
                                         (lambda _ #f))))
                         ;; Both sides are steps: comparing a step with the
                         ;; wizard itself is never equal, and "never equal"
                         ;; is an endless loop.
                         (if (and applied
                                  (not (eq? (wizard-step applied)
                                            (wizard-step current))))
                             (loop applied)
                             ;; An action page is passed by its action, not by
                             ;; an answer: Review once the target is prepared
                             ;; — the confirm did that.
                             (if (and (page-actions? step)
                                      (eq? step 'review)
                                      (server-state-review state)
                                      (review-prepared?
                                       (server-state-review state)))
                                 (loop (wizard-next current))
                                 ;; Otherwise it is reached by going through
                                 ;; it, not by jumping over it.
                                 (error-body 409 "that step has to be answered first")))))))))))))

;;; Review and installation.  The review state owns the prepared target; the
;;; install runs in a thread so /api/progress has something to report.

(define install-log "/var/log/gradus-install.log")

(define (api-review state)
  (let ((review (server-state-review state))
        (answers (wizard-answers (server-state-wizard state))))
    (xml-body
     `(review (@ (prepared ,(if (and review (review-prepared? review)) "yes" "no")))
              (summary ,@(map (lambda (row)
                                `(row (@ (key ,(text-of (car row))))
                                      (value ,(text-of (cdr row)))))
                              (review-summary
                               (or review (review-initial "/mnt/target" ""))
                               answers)))
              ,@(let ((text (and review (review-declaration-text review))))
                  (if text `((declaration ,text)) '()))
              ,@(let ((bad (and review (review-check review))))
                  (if bad `((problem ,bad)) '()))))))

(define (api-review-state state)
  (let ((review (server-state-review state)))
    `(status (@ (prepared ,(if (and review (review-prepared? review)) "yes" "no")))
             ,@(let ((text (and review (review-declaration-text review))))
                 (if text `((declaration ,text)) '())))))

(define (api-review-save state body)
  "Save the prepared declaration and the answers to a directory the operator
names (docs/contract.md §5).  Refused before anything is prepared: there is
no declaration to save.  The directory comes from the operator, not from a
config: it is a path on a mounted medium."
  (let* ((request (and body (read-xml body)))
         (directory (and request (sexp-text request 'directory))))
    (cond
     ((not (and (string? directory) (not (string-null? directory))))
      (error-body 400 "saving needs a directory"))
     ((path-traversal? directory)
      (error-body 400 "the directory may not contain .."))
     ((not (review-prepared? (server-state-review state)))
      (error-body 409 "nothing has been prepared; there is no declaration to save"))
     (else
      (catch #t
        (lambda ()
          (let ((written (review-save (server-state-review state) directory)))
            (xml-body `(saved ,@(map (lambda (path)
                                       `(file (path ,path)))
                                     written)))))
        (lambda (key . args)
          (error-body 500 (format #f "cannot save: ~a" args))))))))

(define (api-install-begin state)
  ;; The first of the two confirmations the contract requires: this erases
  ;; the target.  Preparing is the mount and the render, not the install.
  ;;
  ;; Preparing twice is not a failure.  The second call would find the target
  ;; mounted by the first and refuse to touch the disk it mounted itself, so a
  ;; browser that posted the confirmation twice would be told its own target is
  ;; in use.  A prepared review for the same answers is already the answer.
  (let* ((answers (with-defaults (wizard-answers (server-state-wizard state))))
         (current (server-state-review state)))
    (if (and (review-prepared? current)
             (equal? (review-answers current) answers))
        (xml-body (api-review-state state))
        (catch #t
          (lambda ()
            (let ((prepared (review-prepare answers "" "/mnt/target")))
              (server-state-review-set! state prepared)
              (xml-body (api-review-state state))))
          (lambda (key . args)
            (error-body 500 "could not prepare the target"
                        (cons 'detail (condition-text key args))))))))

(define (api-install-run state)
  (let ((review (server-state-review state)))
    (cond ((not (review-prepared? review))
           (error-body 409 "the target is not prepared yet"))
          ((review-check review)
           => (lambda (message)
                (error-body 409 "the declaration is not installable"
                            (cons 'detail message))))
          (else
           (call-with-new-thread
            (lambda ()
              (catch #t
                (lambda ()
                  ;; The page polls this file (api-progress reads it), so the
                  ;; run opens it before it logs its first line.  Without
                  ;; this the transcript stayed empty for the whole install:
                  ;; log-line had nowhere to write.
                  (log-open install-log)
                  (log-line "install: starting")
                  (review-install review)
                  (log-line "install: finished")
                  (log-close)
                  (server-state-install-set! state (list 'done)))
                (lambda (key . args)
                  (log-line "install: failed: ~a" (cons key args))
                  (log-close)
                  (server-state-install-set!
                   state (list 'failed
                               (if (and (pair? args) (string? (car args)))
                                   (car args)
                                   (format #f "~a: ~s" key args))))))))
           (server-state-install-set! state (list 'running))
           (xml-body `(status (@ (ok "yes")
                                 (log ,install-log))))))))

(define (file-tail path bytes)
  "The last BYTES characters of PATH, or the empty string when it is not
there.  The size comes from stat on the path — Guile has no fstat — and the
read starts at the end of it, so a log that grows during an install is read
once, not in full."
  (if (file-exists? path)
      (let ((size (stat:size (stat path))))
        (call-with-input-file path
          (lambda (port)
            (set-port-position! port (max 0 (- size bytes)))
            (get-string-all port))))
      ""))

(define (api-progress state)
  (let* ((install (server-state-install state))
         (stage (cond ((not install) "idle")
                      ((eq? (car install) 'running) "installing")
                      ((eq? (car install) 'done) "done")
                      (else "failed")))
         ;; Read where the transcript is actually being written: on the live
         ;; medium /var/log is read-only, and log-open falls back to /tmp.
         ;; A reader watching the requested path would report an empty log
         ;; for an install that is in fact being logged.
         (log-path (or (log-file) install-log))
         (log (file-tail log-path 4096)))
    (xml-body
     `(progress (@ (stage ,stage)
                   ;; The log's own location, so it can be read in full
                   ;; elsewhere — docs/pages.md, "Progress and the end of
                   ;; the run".
                   (log-file ,log-path))
                ,@(if (eq? stage "failed")
                      ;; The failing step and why, when the run said so.
                      `((error ,(let ((detail (and (pair? (cdr install))
                                                   (cadr install))))
                                  (if (string? detail) detail "failed"))))
                      '())
                (log ,log)))))

;;; Dispatch.

(define (handle-request state root request body)
  "One request, one answer.  Refuse a body that declares entities before it
reaches the parser, then route; nothing else."
  (let* ((uri (request-uri request))
         (path (uri-path uri))
         (method (request-method request))
         (text (and (eq? method 'POST) (body-text body))))
    (cond
     ((and text (declares-entities? text))
      (error-body 400 "the request body may not declare entities"))
     ((and (eq? method 'GET) (string=? path "/api/wizard"))
      (api-wizard state))
     ((and (eq? method 'POST) (string=? path "/api/wizard/values"))
      (api-values state body))
     ((and (eq? method 'POST) (string=? path "/api/wizard/next"))
      (api-next state))
     ((and (eq? method 'POST) (string=? path "/api/wizard/back"))
      (api-back state))
     ((and (eq? method 'POST) (string=? path "/api/wizard/jump"))
      (api-jump state body))
     ((and (eq? method 'GET) (string=? path "/api/review"))
      (api-review state))
     ((and (eq? method 'POST) (string=? path "/api/review/save"))
      (api-review-save state body))
     ((and (eq? method 'POST) (string=? path "/api/install/begin"))
      (api-install-begin state))
     ((and (eq? method 'POST) (string=? path "/api/install/run"))
      (api-install-run state))
     ((and (eq? method 'GET) (string=? path "/api/progress"))
      (api-progress state))
     ((eq? method 'GET) (serve-static root path))
     (else (error-body 405 "method not allowed")))))

(define (respond handler state root request body)
  "HANDLER answers in text; (web server) writes bytevectors and wants a
length it can put in the headers.  Both listeners go through here, so the
loopback and the LAN cannot drift apart on what the wire carries."
  (let-values (((response payload)
                (handler state root request body)))
    (if (not payload)
        (values response #f)
        (let* ((bytes (string->utf8 payload))
               (length (bytevector-length bytes)))
          (values (build-response
                   #:code (response-code response)
                   #:version (response-version response)
                   #:headers (append (response-headers response)
                                     `((content-length . ,length))))
                  bytes)))))

;;; The listener.  Loopback is the local install: nothing leaves the box, so
;;; it is plain HTTP and asks nothing.  The LAN listener arrives with TLS and
;;; the pairing code, and it is optional — if it cannot start, the loopback
;;; one keeps serving, because an unavailable transport must not take the
;;; installer down with it.

(define* (run-web #:key (address "127.0.0.1") (port 8080)
                  (lan? #f) (lan-address "0.0.0.0") (lan-port 8443)
                  (web-root "gradus/web"))
  "Serve WEB-ROOT and the API on the loopback ADDRESS:PORT, and when LAN? is
set, a second listener for the rest of the network over TLS.  Returns when
the server stops.  The printed code is the one /api/pair accepts: it comes
from the state, because a code that differs from the one the API checks
proves nothing.

Guile's run-server returns when its loop ends — a client that disconnects in
a certain way, a listener that is torn down.  Returning from run-web then
exits the process and takes the front end with it, stranding the browser.  So
the loop is restarted rather than allowed to end: an installer that answers
nobody is worse than one that rebinds."
  (let ((state (make-server-state)))
    (format #t "Web UI:  http://~a:~a/~%" address port)
    (format #t "pairing code: ~a~%" (server-state-code state))
    (force-output)
    (when lan?
      (start-lan! state web-root lan-address lan-port))
    (let loop ()
      (catch #t
        (lambda ()
          (run-server (lambda (request body)
                        (respond handle-request state web-root request body))
                      'http
                      (list #:host address #:port port))
          (loop))
        (lambda (key . args)
          ;; The handler must not throw: standard error may already be
          ;; closed when the serving loop dies, and a `format` that fails
          ;; here would escape this catch and take the whole front end down
          ;; with it — which is what stranded the browser on a page that no
          ;; longer answered.
          (catch #t
            (lambda ()
              (format (current-error-port)
                      "the serving loop stopped (~a); the listener had already bound~%"
                      (apply format #f key args))
              (force-output (current-error-port)))
            (lambda _ #f))
          ;; Restart rather than return: a front end that answers nobody is
          ;; worse than one that rebinds, and the browser driving the install
          ;; is already connected to this listener.
          (loop))))))

(define (start-lan! state web-root address port)
  "The LAN listener on its own thread, so a failure here leaves the loopback
one serving.  Loaded on demand: gnutls and certtool are the LAN listener's
alone, and the modes that never listen on a LAN never load them."
  (call-with-new-thread
   (lambda ()
     (catch #t
       (lambda ()
         (let ((tls (resolve-module '(gradus tls))))
           (format #t "Web UI (LAN): https://~a:~a/~%"
                   (if (member address '("0.0.0.0" "::"))
                       (gethostname)
                       address)
                   port)
           (force-output)
           ((module-ref tls 'run-tls-server)
            (lambda (request body)
              (respond handle-lan state web-root request body))
            #:host address #:port port)))
       (lambda (key . args)
         (format (current-error-port)
                 "the LAN listener is off (~a); the loopback one still serves~%"
                 (and (pair? args) (car args)))
         (force-output (current-error-port)))))))
