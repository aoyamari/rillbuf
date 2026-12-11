;;; view-smoke.el --- Helper for the rillbuf-view smoke test  -*- lexical-binding: t; -*-

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; test/view.test.mjs runs scripts/rillbuf-view in a pseudo-terminal with
;; EMACS pointing at test/view-smoke-emacs, which loads this file after the
;; script's own --eval.  Once the answer is finished, the answer buffer's text
;; and state go to $RILLBUF_SMOKE_OUT and Emacs exits.

;;; Code:

(defvar rillbuf-fixed-width)
(setq rillbuf-fixed-width 60)

(defvar rillbuf-view-smoke--deadline (+ (float-time) 20)
  "When the smoke test gives up.")

(defun rillbuf-view-smoke--check ()
  "Write the finished answer to $RILLBUF_SMOKE_OUT and exit, or try again soon."
  (let ((answer (seq-find (lambda (b) (with-current-buffer b (derived-mode-p 'rillbuf-mode)))
                          (buffer-list)))
        (out (getenv "RILLBUF_SMOKE_OUT")))
    (cond
     ((and answer
           (memq (plist-get (buffer-local-value 'rillbuf--status answer) :state)
                 '(done failed cancelled exited)))
      (with-temp-file out
        (insert (format "buffer: %s\nstate: %s\n---\n" (buffer-name answer)
                        (plist-get (buffer-local-value 'rillbuf--status answer) :state)))
        (insert-buffer-substring-no-properties answer))
      (kill-emacs 0))
     ((> (float-time) rillbuf-view-smoke--deadline)
      (with-temp-file out (insert "state: timeout\n"))
      (kill-emacs 1))
     (t (run-at-time 0.1 nil #'rillbuf-view-smoke--check)))))

(run-at-time 0.1 nil #'rillbuf-view-smoke--check)

;;; view-smoke.el ends here
