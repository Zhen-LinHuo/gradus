;;; tests/review.scm — the review workflow state machine.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (ice-9 format)
             (ice-9 textual-ports)
             (srfi srfi-1)
             (srfi srfi-13)
             (srfi srfi-64)
             (gradus review)
             (gradus answers)
             (gradus serialize))

(define runner (test-runner-simple))
(test-runner-current runner)

  (define %answers
    '((schema-version . 1)
      (profile . "headless")
      (host-name . "box0")
      (timezone . "UTC")
      (locale . "en_US.utf8")
      (keyboard . "us")
      (storage (mode . simple) (disk . "/dev/vda") (filesystem . "ext4"))
      (boot (bootloader . grub-bios) (timeout . 5))
      (users ((name . "alice") (group . "users")))))

  (define %declaration "/tmp/gradus-review-test.scm")

  (define (slurp path)
    (call-with-input-file path get-string-all))

  (define (summary-ref summary key)
    (let ((cell (assq key summary)))
      (and cell (cdr cell))))

  (define (fresh)
    (serialize-to-file %declaration %answers '())
    (review-attach %answers %declaration '() "/tmp/target"
                   "/tmp/gradus-review-answers.scm"))

  (define (with-answer key value)
    (cons (cons key value)
          (filter (lambda (pair) (not (eq? (car pair) key))) %answers)))

  (test-assert "an initial review is not prepared"
    (not (review-prepared? (review-initial "/tmp/target"
                                           "/tmp/gradus-answers.scm"))))

  (test-equal "an unprepared summary comes from the answers"
    "box0"
    (summary-ref (review-summary (review-initial "/tmp/target"
                                                 "/tmp/gradus-answers.scm")
                                 %answers)
                 'host-name))

  (test-assert "an attached declaration prepares the review"
    (review-prepared? (fresh)))

  (test-assert "a well-formed declaration passes the check"
    (not (review-check (fresh))))

  ;; docs/contract.md §5: saving is how a reviewed configuration leaves the
  ;; installer.  Both files are written, and the declaration is byte-identical
  ;; to the one on the target -- a saved copy that differed would be a second
  ;; truth.
  (test-assert "saving writes the declaration and the answers"
    (let* ((dir (string-append (or (getenv "TMPDIR") "/tmp") "/gradus-save-test"))
           (state (fresh))
           (written (review-save state dir)))
      (and (= 2 (length written))
           (member (string-append dir "/config.scm") written)
           (member (string-append dir "/answers.scm") written)
           (file-exists? (string-append dir "/config.scm"))
           (file-exists? (string-append dir "/answers.scm"))
           ;; byte-identical to what is on disk
           (string=? (slurp (string-append dir "/config.scm"))
                     (slurp %declaration))
           ;; and the answers read back as the ones that produced it
           (equal? (read-answers (string-append dir "/answers.scm"))
                   %answers))))

  (test-assert "saving an unprepared review is refused"
    (catch #t
      (lambda ()
        (review-save (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     "/tmp/gradus-save-none")
        #f)
      (lambda args #t)))

  (test-assert "an unchanged review syncs to itself"
    (let* ((state (fresh))
           (after (review-sync state %answers)))
      (equal? (review-answers after) %answers)))

  (test-equal "a settings change re-renders the declaration"
    "renamed"
    (let ((state (fresh)))
      (review-sync state (with-answer 'host-name "renamed"))
      (summary-ref (declaration-summary %declaration) 'host-name)))

  (test-assert "a storage change un-prepares the review"
    (let ((state (fresh)))
      (not (review-prepared?
            (review-sync state
                         (with-answer 'storage
                                      '((mode . simple)
                                        (disk . "/dev/vdb")
                                        (filesystem . "ext4"))))))))

  (test-assert "a hand-edited declaration is noticed"
    (let ((state (fresh)))
      (call-with-output-file %declaration
        (lambda (port)
          (display (slurp %declaration) port)
          (format port "~%;; hand edit~%")))
      (review-hand-edited? state)))

  (test-equal "the summary after a hand edit reads the file"
    "other"
    (let ((state (fresh)))
      ;; The file now says what an edit made it say; the answers still say
      ;; box0, and the file wins.
      (serialize-to-file %declaration (with-answer 'host-name "other") '())
      (summary-ref (review-summary state %answers) 'host-name)))

  (test-assert "a broken declaration fails the check with a message"
    (let ((state (fresh)))
      (call-with-output-file %declaration
        (lambda (port) (format port "(operating-system~%")))
      (let ((problem (review-check state)))
        (and (string? problem)
             (positive? (string-length problem))))))

  ;; docs/contract.md: the NTP policy is off, once or daemon, and the servers
  ;; are used only when it is daemon.  "on"/"off" hid which of the three was
  ;; chosen and what it would synchronise against.
  (test-equal "the review names the NTP policy and servers"
    "UTC, en_US.utf8, keyboard us, ntp daemon (0.pool.ntp.org, 1.pool.ntp.org)"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . daemon)
                                         (servers . ("0.pool.ntp.org"
                                                     "1.pool.ntp.org")))))
     'system))

  (test-equal "the review says once when the policy is once"
    "UTC, en_US.utf8, keyboard us, ntp once"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . once))))
     'system))

  (test-equal "the review says off when the policy is off"
    "UTC, en_US.utf8, keyboard us, ntp off"
    (summary-ref
     (review-summary (review-initial "/tmp/target" "/tmp/gradus-answers.scm")
                     (with-answer 'ntp '((policy . off))))
     'system))


  ;; The interactive path runs the pre-install script too: the wizard stores
  ;; one, and a script that silently never runs is not a setting the operator
  ;; chose (docs/contract.md, scripts).
  (test-assert "the interactive install runs the pre-install script"
    (let* ((root (string-append (or (getenv "TMPDIR") "/tmp")
                                "/gradus-review-install-"
                                (number->string (getpid))))
           (script (string-append root "/pre.sh"))
           (marker (string-append root "/marker"))
           (utils (resolve-interface '(gradus utils)))
           (real (variable-ref (module-variable utils 'run-command/stream))))
      (variable-set! (module-variable utils 'run-command/stream)
                     (lambda (program . args)
                       ;; `guix system init' is the one command this host
                       ;; cannot run; everything else really runs.
                       (if (and (equal? program "guix") (member "init" args))
                           0
                           (apply real program args))))
      (dynamic-wind
       (lambda ()
         (system* "mkdir" "-p" root)
         (call-with-output-file script
           (lambda (port) (format port "#!/bin/sh\ntouch ~a\n" marker))))
       (lambda ()
         (serialize-to-file %declaration %answers '())
         (review-install
          (review-attach (acons 'scripts `((pre-install . ,script))
                                ;; A scripts section is a schema-2 key: the
                                ;; review validates before running anything.
                                (with-answer 'schema-version 2))
                         %declaration '() root
                         "/tmp/gradus-review-answers.scm"))
         (file-exists? marker))
       (lambda ()
         (variable-set! (module-variable utils 'run-command/stream) real)
         (system* "rm" "-rf" root)))))

  ;; The review's summary and its menu share one box, and the menu is anchored
  ;; to its last interior line.  Both real sizes have to fit: a row-start below
  ;; 1 means the two are drawn over each other, which is how the ninth row used
  ;; to disappear under the menu's label and read as part of it.
  ;;
  ;; The row count comes from the summary itself rather than a remembered
  ;; number.  declaration-rows emits the same keys before and after prepare, so
  ;; the unprepared menu is the smaller of the two and the prepared one is the
  ;; binding case -- and a row added later has to fail here rather than quietly
  ;; re-creating the overlap on a 24-line terminal.
  (define (summary-rows)
    (length (review-summary (fresh) %answers)))

  (define (fits? prepared?)
    (let* ((menu (review-menu prepared?))
           (layout (review-layout 24 (summary-rows) (length menu))))
      (and (>= (car layout) 1)                       ; nothing overlaps
           (= (cdr layout) (- 22 (length menu)))     ; menu anchored at the bottom
           (<= (+ (cdr layout) (length menu)) 22)))) ; last option inside the box

  (test-assert "the console review fits a 24-line terminal before prepare"
    (fits? #f))

  (test-assert "the console review fits a 24-line terminal after prepare"
    (fits? #t))

  (test-assert "the summary has the rows the review draws"
    ;; Guards the derivation itself: if declaration-rows stopped emitting a
    ;; key the layout would still fit and the test would still pass, so the
    ;; count is pinned here as well.
    (= (summary-rows) 10))

  (test-assert "the two separate declaration entries would not fit"
    ;; The constraint the merged entry exists to satisfy: ten summary rows
    ;; against a twelve-entry menu needs 23 lines of a 24-line box, one more
    ;; than there is.
    (let ((layout (review-layout 24 (summary-rows) 12)))
      (< (car layout) 1)))

  (define (network-rows network)
    (review-summary (fresh)
                    (append '((schema-version . 1))
                            (list (cons 'network network)))))

  (test-equal "a wired connection is named by its interface and addressing"
    "enp1s0, ethernet, DHCP"
    (cdr (assq 'network
               (network-rows '((interface . "enp1s0")
                              (kind . ethernet)
                              (management . dhcp))))))

  (test-equal "a static address is shown as the operator set it"
    "enp1s0, ethernet, static 192.168.1.10/24"
    (cdr (assq 'network
               (network-rows '((interface . "enp1s0")
                              (kind . ethernet)
                              (management . static)
                              (address . "192.168.1.10/24"))))))

  (test-equal "a wireless connection shows its security, SSID and policy"
    "wlp0s20f0u5u2, wireless, DHCP, wpa-eap ExampleNet, \
credentials live session only"
    (cdr (assq 'network
               (network-rows '((interface . "wlp0s20f0u5u2")
                              (kind . wireless)
                              (management . dhcp)
                              (security . wpa-eap)
                              (ssid . "ExampleNet"))))))

  (test-assert "an explicit keep says the credentials are saved"
    (string-contains
     (cdr (assq 'network
                (network-rows '((interface . "wlp0s20f0u5u2")
                               (kind . wireless)
                               (management . dhcp)
                               (security . wpa-psk)
                               (ssid . "ExampleNet")
                               (persist-credentials . #t)))))
     "credentials saved to the target keyfile"))

  (test-assert "the review names the policy but never the secret"
    ;; The passphrase is in the answers; it must not reach the summary.  The
    ;; contract is explicit: the review shows which policy was chosen and
    ;; never shows the secret itself.
    (let ((value
           (cdr (assq 'network
                      (network-rows '((interface . "wlp0s20f0u5u2")
                                     (kind . wireless)
                                     (management . dhcp)
                                     (security . wpa-psk)
                                     (ssid . "ExampleNet")
                                     (passphrase . "supersecret")
                                     (eap ((identity . "alice")
                                           (password . "eapsecret")))))))))
      (and (string-contains value "wpa-psk ExampleNet")
           (not (string-contains value "supersecret"))
           (not (string-contains value "eapsecret"))
           (not (string-contains value "alice")))))

  ;; The review menu's indices are what a change to it silently breaks: an
  ;; off-by-one does not raise, it opens the wrong page.  Every entry of both
  ;; menus is checked against what it must do, and the jump offset is derived
  ;; from the menu rather than counted.
  (define (menu-actions prepared?)
    (let ((menu (review-menu prepared?)))
      (map (lambda (index) (cons index (review-action prepared? index menu)))
           (iota (length menu)))))

  (test-equal "every entry of the console menu before prepare means what it says"
    '((0 . prepare) (1 . jump) (2 . jump) (3 . jump) (4 . jump) (5 . jump)
      (6 . jump) (7 . add-file) (8 . add-script))
    (menu-actions #f))

  (test-equal "every entry of the console menu after prepare means what it says"
    '((0 . install) (1 . declaration) (2 . save) (3 . jump) (4 . jump)
      (5 . jump) (6 . jump) (7 . jump) (8 . jump) (9 . add-file)
      (10 . add-script))
    (menu-actions #t))

  (test-equal "the jump offset is where the first change entry sits"
    '(1 . 3)
    (cons (review-jump-offset (review-menu #f))
          (review-jump-offset (review-menu #t))))

  (test-equal "the menu's change entries and the steps they jump to agree"
    ;; Both come from one table, so they cannot drift apart -- what this pins
    ;; is the order itself: a page renamed in the table shows up here, and a
    ;; page added to it appears in both halves at once.
    (list (filter (lambda (entry) (string-prefix? "change " entry))
                  (review-menu #t))
          (review-jumps))
    '(("change localisation" "change storage" "change boot loader"
       "change software" "change network" "change users")
      (locale storage boot software network users)))

  (test-assert "the additions are the last two entries of both menus"
    (let ((last-two (lambda (menu)
                      (list-tail menu (- (length menu) 2)))))
      (and (equal? (last-two (review-menu #f)) '("add a file" "add a script"))
           (equal? (last-two (review-menu #t)) '("add a file" "add a script")))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
