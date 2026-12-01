;;; gradus/script.scm — command-line entry point.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus script)
  #:use-module (gradus answers)
  #:use-module (gradus config)
  #:use-module ((gradus install) #:prefix install:)
  #:use-module (gradus render)
  #:use-module (gradus utils)
  #:use-module (guix build utils)
  #:use-module (ice-9 format)
  #:use-module (ice-9 string-fun)
  #:use-module (srfi srfi-1)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-35)
  #:export (main
            parse-arguments
            absolute-path
            apply-proxy-environment
            install-answers
            install-config
            web-root))

(define %version "0.3.0")
(define %contract-version 1)

;; The installation backend moved to (gradus install); the CLI keeps its
;; historical names for the tests and for callers.
(define apply-proxy-environment install:apply-proxy-environment)
(define install-answers install:install-answers)
(define install-config install:install-config)

(define (absolute-path path)
  "Return PATH as an absolute path, resolved against the working directory.
`load' resolves relative names against the load path, so a relative --config
argument must be made absolute before it is loaded."
  (if (string-prefix? "/" path)
      path
      (string-append (getcwd) "/" path)))


(define (throw-message key args)
  "What a throw has to say.  A condition speaks for itself; a Guile error
carries a format and its irritants behind a leading #f, and taking that #f
as the message hid every failure behind a bare `failed: #f'.  Anything else
is printed as it stands: a wrong message is worse than no message, but no
message at all is worse than both."
  (cond ((and (pair? args) (message-condition? (car args)))
         (condition-message (car args)))
        ((and (>= (length args) 2) (string? (cadr args)))
         (or (catch #t
               (lambda () (apply format #f (cadr args) (cddr args)))
               (lambda _ #f))
             (format #f "~a" key)))
        (else (format #f "~a ~s" key args))))

(define (usage)
  "Print the command synopsis."
  (display "\
Usage: gradus --tui
       gradus --config FILE [--root DIR] [--dry-run]
       gradus --answers FILE [--root DIR] [--dry-run]
       gradus --version
       gradus --help

Options:
  --tui           interactive installer (console)
  --config FILE   install this operating-system declaration
  --answers FILE  install from an answer file (the target disk is prepared)
  --root DIR      mount point for the target (default: /mnt)
  --dry-run       check and print the plan; write nothing
  --log FILE      also write the transcript to FILE
  --version       print the product and contract versions
  --help          print this text
"))

(define (usage-error fmt . args)
  "Raise a usage error."
  (throw 'gradus-usage (apply format #f fmt args)))

(define (parse-arguments args)
  "Parse command-line ARGS (without the program name) into an alist.  Unknown
options and missing values are usage errors."
  (let loop ((args args) (result '()))
    (match args
      (() (reverse result))
      (("--answers" value . rest)
       (loop rest (acons 'answers value result)))
      (("--config" value . rest)
       (loop rest (acons 'config value result)))
      (("--root" value . rest)
       (loop rest (acons 'root value result)))
      (("--log" value . rest)
       (loop rest (acons 'log value result)))
      (("--tui" . rest)
       (loop rest (acons 'tui? #t result)))
      (("--dry-run" . rest)
       (loop rest (acons 'dry-run? #t result)))
      (("--version" . rest)
       (loop rest (acons 'version? #t result)))
      (("--help" . rest)
       (loop rest (acons 'help? #t result)))
      ((option . _)
       (usage-error "unknown or incomplete option: ~a" option)))))

;;; The interactive front end.  A person is installing, so the web front end
;;; is tried first — it is the friendlier surface — and the console is the
;;; fallback: the web server needs its assets and a free port, and a machine
;;; that has neither still has to be installable.

(define (web-root)
  "Where the browser's own files live, or #f when they are not there.  The
environment variable wins — the live medium sets it — then the checkout's
gradus/web when the installer is run from the repository."
  (let ((candidates (filter identity
                            (list (getenv "GRADUS_WEB_ROOT")
                                  "gradus/web"))))
    (find (lambda (path) (file-exists? path)) candidates)))

(define (run-tui opts)
  "Run the console front end.  Loaded on demand: it needs guile-ncurses, and
the modes that do not show it should not pay for it."
  ((module-ref (resolve-module '(gradus tui)) 'run-tui)
   (assoc-ref opts 'dry-run?)))

(define (run-interactive opts)
  "Start the web front end; when it cannot start, run the console.  Either
way a person gets an installer — which surface happens to be available must
not decide whether the machine can be installed.  Validation mode stays on
the console: the web server has no notion of --dry-run, and sending it there
would install for real."
  (if (assoc-ref opts 'dry-run?)
      (begin
        (log-line "validation mode runs on the console")
        (run-tui opts))
      (let ((root (web-root)))
        (if (not root)
            (begin
              (log-line "no web assets found; using the console")
              (run-tui opts))
            (catch #t
              (lambda ()
                ((module-ref (resolve-module '(gradus server)) 'run-web)
                 #:web-root root
                 ;; A person is installing, and the LAN listener is the half
                 ;; another machine drives; if it cannot start, run-web says
                 ;; so and the loopback one keeps serving.
                 #:lan? #t
                 ;; The medium sets this to 0.0.0.0: it has no browser of
                 ;; its own, so a loopback bind would leave nothing to
                 ;; reach (webui.md, Reach).
                 #:address (or (getenv "GRADUS_WEB_ADDRESS") "127.0.0.1"))
                0)
              (lambda (key . args)
                (log-line "the web front end could not start (~a); using the console"
                          (throw-message key args))
                (run-tui opts)))))))

(define (run opts)
  "Dispatch on parsed options OPTS and return an exit status."
  (cond
   ((assoc-ref opts 'tui?)
    (run-tui opts))
   ((assoc-ref opts 'help?)
    (usage)
    0)
   ((assoc-ref opts 'version?)
    (format #t "gradus ~a (contract ~a)~%" %version %contract-version)
    0)
   ((assoc-ref opts 'help?)
    (usage)
    0)
   ((assoc-ref opts 'log)
    (log-open (assoc-ref opts 'log))
    (run (alist-delete 'log opts)))
   ((assoc-ref opts 'answers)
    (let ((answers-file (absolute-path (assoc-ref opts 'answers)))
          (root (or (assoc-ref opts 'root) "/mnt")))
      (unless (file-exists? answers-file)
        (log-line "no such answer file: ~a" answers-file)
        (exit +exit-validation+))
      (if (assoc-ref opts 'dry-run?)
          (begin
            (display (plan->string
                      (configuration-plan
                       (render-answers
                        (validate-answers (read-answers answers-file))))))
            0)
          (begin
            (unless (zero? (getuid))
              (log-line "must run as root to install")
              (exit +exit-target+))
            (catch #t
              (lambda () (install-answers answers-file root) 0)
              (lambda (key . args)
                (log-line "answers installation failed: ~a"
                          (throw-message key args))
                (exit +exit-validation+))))))
    )
   ((assoc-ref opts 'config)
    (let ((config (absolute-path (assoc-ref opts 'config)))
          (root (or (assoc-ref opts 'root) "/mnt")))
      (unless (file-exists? config)
        (log-line "no such configuration: ~a" config)
        (exit +exit-validation+))
      (catch #t
        (lambda ()
          (let ((plan (configuration-plan (load-configuration config))))
            (if (assoc-ref opts 'dry-run?)
                (begin
                  (display (plan->string plan))
                  0)
                (begin
                  (unless (zero? (getuid))
                    (log-line "must run as root to install")
                    (exit +exit-target+))
                  (install-config config root)
                  0))))
        (lambda (key . args)
          (log-line "invalid configuration: ~a" args)
          (exit +exit-validation+)))))
   (else
    ;; Contract §2's interactive mode: `gradus` with nothing else.  The web
    ;; front end is preferred and the console is the fallback.
    (run-interactive opts))))

(define (main args)
  "Entry point.  ARGS includes the program name."
  (catch 'gradus-usage
    (lambda ()
      (let ((opts (parse-arguments (cdr args))))
        (exit (run opts))))
    (lambda (key . args)
      (format (current-error-port) "~a~%" (car args))
      (usage)
      +exit-usage+)))

;;; Run when this file is executed rather than imported: the tests import the
;;; module, so the entry point is guarded by the program name.
(if (and (pair? (command-line))
         (string-suffix? "gradus/script.scm" (car (command-line))))
    (exit (main (command-line))))
