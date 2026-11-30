;;; tests/live.scm — the live medium carries what the web front end needs,
;;; as the Live medium section of docs/webui.md says.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-1)
             (srfi srfi-64)
             (ice-9 format)
             (ice-9 textual-ports))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (slurp path)
  (call-with-input-file path get-string-all))

;;; "gradus/web/ — the shell, the four token files, app.js."
;;; The medium cannot carry what the repository does not have.

(for-each
 (lambda (file)
   (test-assert (format #f "the checkout has ~a" file)
     (file-exists? file)))
 '("gradus/web/index.html"
   "gradus/web/frame.css"
   "gradus/web/app.js"
   "gradus/web/tokens/apple.css"
   "gradus/web/tokens/expo.css"
   "gradus/web/tokens/dell-1996.css"
   "gradus/web/tokens/opencode.css"))

;;; "GRADUS_WEB_ROOT — where those files are, set for the live system so the
;;; installer finds them without guessing."

(let ((live (slurp "conf/live.scm")))
  (test-assert "the medium puts the browser's own files on the system"
    (string-contains live "gradus/web"))
  (test-assert "and tells the installer where they are"
    (string-contains live "GRADUS_WEB_ROOT")))

;;; "gnutls — the Scheme bindings and certtool, which makes the certificate.
;;; Only the LAN listener needs it."

(let ((live (slurp "conf/live.scm")))
  (test-assert "the medium carries gnutls, bindings and certtool alike"
    (string-contains live "gnutls")))

;;; The assets the medium ships are the ones the tests read: a token file
;;; that vanishes would leave the shell unstyled on the machine being
;;; installed, with no network to fetch a replacement from.

(test-assert "every style the switcher offers is present"
  (every (lambda (style)
           (file-exists? (format #f "gradus/web/tokens/~a.css" style)))
         '("apple" "expo" "dell-1996" "opencode")))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
