;;; tests/script.scm — unit tests for argument handling and planning.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (srfi srfi-1)
             (gnu system file-systems)
             (gnu system uuid)
             (gradus script)
             (gradus config))

(define runner (test-runner-simple))
(test-with-runner runner

  (test-begin "arguments")

  (test-equal "absolute paths pass through"
    "/tmp/x.scm"
    (absolute-path "/tmp/x.scm"))

  (test-equal "relative paths resolve against the working directory"
    (string-append (getcwd) "/system.scm")
    (absolute-path "system.scm"))

  (test-equal "version flag"
    '((version? . #t))
    (parse-arguments '("--version")))

  (test-equal "config with root"
    '((config . "system.scm") (root . "/target"))
    (parse-arguments '("--config" "system.scm" "--root" "/target")))

  (test-assert "unknown option is a usage error"
    (catch 'gradus-usage
      (lambda () (parse-arguments '("--nonsense")) #f)
      (lambda args #t)))

  (test-assert "a dangling option is a usage error"
    (catch 'gradus-usage
      (lambda () (parse-arguments '("--config")) #f)
      (lambda args #t)))

  (test-end "arguments")

  (test-begin "file-system-source")

  (test-equal "label becomes LABEL="
    "LABEL=root"
    (file-system-source
     (file-system (mount-point "/") (device (file-system-label "root"))
                  (type "ext4"))))

  (test-equal "UUID object becomes UUID="
    "UUID=12345678-1234-1234-1234-123456789abc"
    (file-system-source
     (file-system (mount-point "/")
                  (device (uuid "12345678-1234-1234-1234-123456789abc"))
                  (type "ext4"))))

  (test-equal "a device path is passed through"
    "/dev/sda2"
    (file-system-source
     (file-system (mount-point "/") (device "/dev/sda2") (type "ext4"))))

  (test-end "file-system-source")

  (test-begin "proxy environment")

  (apply-proxy-environment
   '((proxy (http . "http://proxy.example.net:3128")
            (https . "http://proxy.example.net:3128")
            (no-proxy . ("localhost" "cache.example.net")))))

  (test-equal "http_proxy is set" "http://proxy.example.net:3128"
    (getenv "http_proxy"))
  (test-equal "no_proxy joins the list" "localhost,cache.example.net"
    (getenv "no_proxy"))

  (test-end "proxy environment")

  (test-begin "ordering")

  (let* ((ordered (map file-system-mount-point
                       (order-file-systems
                        (list (file-system (mount-point "/home")
                                           (device "/dev/sda3") (type "ext4"))
                              (file-system (mount-point "/boot/efi")
                                           (device "/dev/sda1") (type "vfat"))
                              (file-system (mount-point "/boot")
                                           (device "/dev/sda4") (type "ext4"))
                              (file-system (mount-point "/")
                                           (device "/dev/sda2") (type "ext4"))))))
         (index-of (lambda (point)
                     (list-index (lambda (p) (string=? p point)) ordered))))
    (test-equal "the root is mounted first" "/" (car ordered))
    (test-assert "a parent is mounted before its child"
      (< (index-of "/boot") (index-of "/boot/efi"))))

  (test-end "ordering"))

;; The interactive mode prefers the web front end, so its assets have to be
;; findable: without them the installer falls back to the console.
(test-with-runner runner
  (test-assert "the browser's assets are found when run from a checkout"
    (let ((root (web-root)))
      (and root (file-exists? (string-append root "/index.html"))
             (file-exists? (string-append root "/frame.css"))))))

;;; The command-line overrides.  The answer file describes a machine; the
;;; command line says what is true right now, and the merge happens here.

(test-with-runner runner

  (test-begin "command-line overrides")

  (test-equal "target overrides the disk the answers named"
    "/dev/sdb"
    (assq-ref (assq-ref (cli-overrides '((target . "/dev/sdb"))
                                       '((storage (mode . simple)
                                                  (disk . "/dev/sda"))))
                        'storage)
              'disk))

  (test-equal "target also moves a BIOS bootloader"
    "/dev/sdb"
    (assq-ref (assq-ref (cli-overrides '((target . "/dev/sdb"))
                                       '((storage (mode . simple)
                                                  (disk . "/dev/sda"))
                                         (boot (bootloader . grub-bios)
                                               (target . "/dev/sda"))))
                        'boot)
              'target))

  (test-equal "target leaves an absent boot section absent"
    #f
    (assq-ref (cli-overrides '((target . "/dev/sdb"))
                             '((storage (mode . simple) (disk . "/dev/sda"))))
              'boot))

  (test-assert "erase grants consent"
    (assq-ref (assq-ref (cli-overrides '((erase? . #t))
                                       '((storage (mode . simple)
                                                  (disk . "/dev/sda"))))
                        'storage)
              'erase))

  (test-assert "erase without a storage section invents nothing"
    (not (assq-ref (cli-overrides '((erase? . #t)) '()) 'storage)))

  (test-equal "proxy sets both schemes"
    "http://proxy.example.net:3128"
    (assq-ref (assq-ref (cli-overrides
                         '((proxy . "http://proxy.example.net:3128")) '())
                        'proxy)
              'https))

  (test-equal "no-proxy is split and trimmed"
    '("localhost" "cache.example.net")
    (assq-ref (assq-ref (cli-overrides
                         '((no-proxy . " localhost , cache.example.net ,"))
                         '())
                        'proxy)
              'no-proxy))

  (test-equal "an untouched answer keeps its own proxy"
    "http://from-file.example.net:3128"
    (assq-ref (assq-ref (cli-overrides '()
                                       '((proxy (http . "http://from-file.example.net:3128"))))
                        'proxy)
              'http))

  (test-assert "an answer with no overrides is unchanged"
    (equal? '((host-name . "box"))
            (cli-overrides '() '((host-name . "box")))))

  (test-assert "--config and --answers together are refused"
    (catch 'gradus-usage
      (lambda () (check-option-combinations
                  '((config . "c.scm") (answers . "a.scm"))) #f)
      (lambda args #t)))

  (test-assert "--yes without --erase is refused"
    (catch 'gradus-usage
      (lambda () (check-option-combinations '((yes? . #t))) #f)
      (lambda args #t)))

  (test-assert "--target with --config is refused"
    (catch 'gradus-usage
      (lambda () (check-option-combinations
                  '((config . "c.scm") (target . "/dev/sdb"))) #f)
      (lambda args #t)))

  (test-assert "--yes with --erase is accepted"
    (catch 'gradus-usage
      (lambda () (check-option-combinations '((yes? . #t) (erase? . #t))) #t)
      (lambda args #f)))

  (test-end "command-line overrides"))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
