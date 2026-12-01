;;; The profile is derived and X follows the environment
;;; (docs/pages.md, page 6).  Both are places where the same decision used to
;;; be written twice and could therefore disagree.
(use-modules (srfi srfi-1) (srfi srfi-64) (ice-9 format)
             (gradus pages) (gradus wizard) (gradus render))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (software-with envs custom? extra)
  (page-apply 'software
              (wizard-set (wizard-set (make-wizard) 'desktop
                                      (list (cons 'environments envs)))
                          'profile (if (pair? envs) "desktop" "headless"))
              (list "" (if custom? "yes" "no") "" (if extra extra "") "")))

;; The Desktop page decides; Software only reports.
(let ((desktop (software-with '(gnome) #f #f)))
  (test-equal "choosing an environment makes the profile desktop"
    "desktop" (assq-ref (wizard-answers desktop) 'profile)))

(let ((headless (software-with '() #f #f)))
  (test-equal "choosing none leaves it headless"
    "headless" (assq-ref (wizard-answers headless) 'profile)))

(let ((custom (software-with '(gnome) #t #f)))
  (test-equal "the custom switch is the one thing this page decides"
    "custom" (assq-ref (wizard-answers custom) 'profile)))

;; The Desktop page no longer writes a profile that could contradict it: it
;; records the environments only.
(let ((after-desktop (page-apply 'desktop (make-wizard)
                                 (list "yes" "no" "no" "no" "no" "no"))))
  (test-equal "the desktop page records the environment"
    '(gnome) (assq-ref (assq-ref (wizard-answers after-desktop) 'desktop)
                       'environments))
  (test-assert "and it does not need the software page to fix the profile"
    (equal? "desktop" (assq-ref (wizard-answers after-desktop) 'profile))))

;; X follows the environment, not the presence of any desktop at all.
(test-assert "sway is Wayland and needs no X" (not (environment-needs-x? 'sway)))
(test-assert "gnome brings its own session" (not (environment-needs-x? 'gnome)))
(test-assert "i3 needs an X server" (environment-needs-x? 'i3))
(test-assert "so does openbox" (environment-needs-x? 'openbox))

(test-assert "a sway-only answer needs no X"
  (not (answers-need-x? '((desktop (environments sway))))))
(test-assert "a sway and i3 answer does"
  (answers-need-x? '((desktop (environments sway i3)))))
(test-assert "a headless answer needs none"
  (not (answers-need-x? '())))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
