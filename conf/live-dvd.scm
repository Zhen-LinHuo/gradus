;; The DVD medium: the live installer plus the closures of every system the
;; guided wizard can produce, so any guided installation finishes offline.
;;
;; Build (from the repository root):
;;
;;   make dvd
;;
;; Why this shape.  A live medium mounts /gnu/store read-only with a tmpfs
;; overlay, so importing a bundle at install time would spend RAM proportional
;; to the closure.  The closures have to BE in the image's store.  guix system
;; image copies the closure of the live operating-system and nothing else, so
;; the live system must depend on the other systems.
;;
;; operating-system-derivation is monadic, so it cannot be spliced into a
;; plain record field.  A service whose extension targets system-service-type
;; can return a monadic value, and system-derivation collects extensions with
;; mapm/accumulate-builds — so one such service per guided case carries that
;; case's system derivation, and with it the whole closure, into the image.
;;
;; Two shapes are load-bearing:
;;   - the extension value must be a list of entries (system-derivation
;;     concatenates them);
;;   - each entry must be a two-element list (name item), because the image
;;     builder matches it as (target source).
;;
;; The cases come from the same code the installer uses (render-answers over
;; %known-environments and the package-group manifests), so a new environment
;; or a new group grows the medium with no edit here.

(use-modules (gnu)
             (gnu services)
             (gnu system)
             (guix monads)     ;mlet
             (guix store)      ;%store-monad
             (gradus answers)
             (gradus package-groups)
             (gradus render)
             (ice-9 format)
             (srfi srfi-1)
             (srfi srfi-26))

;; live.scm defines live-os, the interactive medium this one extends.
;; load resolves relative to THIS file, so the name carries no directory.
(load "live.scm")

(define all-groups (package-group-ids))

(define (answers-with profile environments)
  "Answers selecting PROFILE and ENVIRONMENTS, with every group selected.

The groups are additive, so taking all of them in each case covers every
combination the software page can produce."
  (let ((desktop (and (pair? environments)
                      `((environments . ,environments)))))
    ;; The base answers carry a profile of their own; leaving it in place
    ;; would make assq-ref find "headless" first and turn every desktop case
    ;; headless.
    (append (filter (lambda (entry) (not (eq? (car entry) 'profile)))
                    '((schema-version . 2)
                      (profile . "headless")
                      (storage (mode . simple) (disk . "/dev/vda"))
                      (boot (bootloader . grub-bios))
                      (users ((name . "dvd") (group . "users")))))
            `((profile . ,profile)
              (software (package-groups . ,all-groups)))
            (if desktop `((desktop ,@desktop)) '()))))

;; One case per environment, plus the no-environment (headless) path.
;; (A variable definition cannot carry a docstring; the comment does the job.)
(define guided-cases
  (cons (cons 'headless (answers-with "headless" '()))
        (map (lambda (environment)
               (cons environment (answers-with "desktop" (list environment))))
             %known-environments)))

(define seed-service-type
  (service-type
   (name 'gradus-dvd-seed)
   (description "Carry another system's closure into this system's store.")
   (extensions
    (list (service-extension
           system-service-type
           (lambda (wrapped)
             (let ((case (car wrapped)))
               (mlet %store-monad ((drv (operating-system-derivation (render-answers (cdr case)))))
                 (return (list (list (format #f "gradus-dvd-~a" (car case))
                                     drv)))))))))))

(define live-dvd
  (operating-system
    (inherit live-os)
    (services
     (append live-services
             ;; service is a macro: cut cannot apply it.
             (map (lambda (case)
                    ;; A pair as a service value confuses the extension
                    ;; machinery; wrap it in a list.
                    (service seed-service-type (list case)))
                  guided-cases)))))

live-dvd
