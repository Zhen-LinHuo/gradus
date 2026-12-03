;;; tests/channels.scm — the channel table becomes a channel file.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;; The answers carry channels as a table (name, pin) because that is what an
;; operator fills in.  Guix reads a channel file.  The translation is the whole
;; subject here: a wrong shape is a channel that silently does not apply.

(use-modules (srfi srfi-64)
             (srfi srfi-1)
             (gradus channels))

(define runner (test-runner-simple))
(test-with-runner runner

  (test-begin "channels")

  (test-equal "a bare known name is the distribution's own"
    "https://git.guix.gnu.org/guix.git"
    (channel-url "guix"))

  (test-equal "the project's channel resolves to its repository"
    "https://github.com/Zhen-LinHuo/capsa.git"
    (channel-url "capsa"))

  (test-equal "a URL is used as it stands"
    "https://example.net/chan.git"
    (channel-url "https://example.net/chan.git"))

  (test-assert "an unknown name is not guessed into a URL"
    (equal? "not-a-repository" (channel-url "not-a-repository")))

  (test-assert "a channel file is a channel list"
    (string-contains (channel-file
                      '(((channel . "guix") (pin . "d69c96f0000000000000000000000000000000aa"))))
                     "(cons*"))

  (test-assert "a pinned channel carries its commit"
    (string-contains (channel-file
                      '(((channel . "guix")
                         (pin . "d69c96f0000000000000000000000000000000aa"))))
                     "d69c96f0000000000000000000000000000000aa"))

  (test-assert "a pinned channel carries an introduction"
    (string-contains (channel-file
                      '(((channel . "guix")
                         (pin . "d69c96f0000000000000000000000000000000aa"))))
                     "make-channel-introduction"))

  (test-assert "an unpinned channel has no commit line"
    (not (string-contains (channel-file '(((channel . "guix")))) "commit")))

  (test-assert "the distribution's channels stay available"
    (string-contains (channel-file '(((channel . "capsa")))) "%default-channels"))

  (test-assert "two channels are both written"
    (let ((text (channel-file '(((channel . "guix") (pin . "aaa"))
                                ((channel . "capsa") (pin . "bbb"))))))
      (and (string-contains text "'guix")
           (string-contains text "'capsa"))))

  (test-end "channels"))
