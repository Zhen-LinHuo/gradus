;;; guided-systems.scm — every system the guided wizard can produce.
;;;
;;; The DVD image must let any guided (non-custom) installation finish without
;;; a network.  That means the store has to carry the *closures* of every
;;; system those choices can build — not a list of package names, because four
;;; of the desktop environments arrive as services and their packages are
;;; reachable only through the service definitions.
;;;
;;; So nothing here is written by hand: each case is rendered by the same code
;;; the installer uses, the operating-system it produces is lowered to a
;;; derivation, and the image build depends on those derivations.  A new
;;; environment in %known-environments or a new group under
;;; manifests/package-groups grows the set with no edit here.
;;;
;;; Usage:
;;;   guile -L . scripts/guided-systems.scm            # one .drv per line
;;;   guile -L . scripts/guided-systems.scm --packages # package names (inspection)
;;;
;;; The .drv paths are what `make dvd` hands to the image declaration; building
;;; them is what puts their closures in the store, and therefore in the image.

(use-modules (gradus answers)
             (gradus package-groups)
             (gradus render)
             (gnu system)
             (guix derivations)
             (guix monads)
             (guix packages)
             (guix store)
             (ice-9 format)
             (ice-9 match)
             (srfi srfi-1)
             (srfi srfi-26))

(define (base-answers)
  `((schema-version . 2)
    (profile . "headless")
    (storage (mode . simple) (disk . "/dev/vda"))
    (boot (bootloader . grub-bios))
    (users ((name . "dvd-probe") (group . "users")))))

(define all-groups (package-group-ids))

(define (answers-with profile environments)
  "Answers selecting PROFILE and ENVIRONMENTS, with every group selected.

The groups are additive, so taking all of them in each case already covers
every combination the software page can produce."
  (let ((desktop (and (pair? environments)
                      `((environments . ,environments)))))
    ;; The base carries a profile of its own; leaving it makes assq-ref find
    ;; "headless" first and every desktop case headless.
    (append (filter (lambda (entry) (not (eq? (car entry) 'profile)))
                    (base-answers))
            `((profile . ,profile)
              (software (package-groups . ,all-groups)))
            (if desktop `((desktop ,@desktop)) '()))))

;; One case per environment, plus the no-environment (headless) path.  Each
;; carries every group: the union over environments therefore covers every
;; combination the wizard can produce.
(define cases
  (cons (cons 'headless (answers-with "headless" '()))
        (map (lambda (environment)
               (cons environment
                     (answers-with "desktop" (list environment))))
             %known-environments)))

(define mode
  (match (cdr (command-line))
    (("--packages") 'packages)
    (() 'systems)
    ((other) (error "unknown argument" other))))

;; operating-system-derivation returns a *monadic value* in this Guix (its
;; docstring says so: "SYSTEM contains the derivation as a monadic value"), so
;; it has to be run against a store rather than used as a derivation directly.
(define store (open-connection))

(define (system-of answers)
  (run-with-store store
    (operating-system-derivation (render-answers answers))))

(match mode
  ('packages
   (let ((all (delete-duplicates
               (append-map (compose operating-system-packages
                                    render-answers
                                    cdr)
                           cases)
               (lambda (a b)
                 (string=? (package-full-name a) (package-full-name b))))))
     (for-each (lambda (p)
                 (format #t "~a~%" (package-full-name p)))
               (sort all (lambda (a b)
                           (string< (package-full-name a)
                                    (package-full-name b)))))
     (format (current-error-port) "~a packages across ~a guided cases~%"
             (length all) (length cases))))
  ('systems
   (for-each (lambda (case)
               (format #t "~a~%" (derivation-file-name (system-of (cdr case)))))
             cases)
   (format (current-error-port) "~a guided cases~%" (length cases))))
