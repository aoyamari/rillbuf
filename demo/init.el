;;; init.el --- The look of the demo recording  -*- lexical-binding: t; -*-

;; Loaded after rillbuf by scripts/record-demo.sh (and by demo/emacs for
;; scripts/rillbuf-view).  Only the look: a dark theme, no splash screen, and
;; answers as wide as the 120-column recording.

(setq inhibit-startup-screen t
      initial-scratch-message nil
      ring-bell-function #'ignore
      echo-keystrokes 0.2)
(with-eval-after-load 'rillbuf-render
  (setq rillbuf-max-width 116))
(menu-bar-mode -1)
;; Emacs prints "For information about GNU Emacs..." before this file loads
;; and only a user's own init file can turn it off: clear it afterwards.
(add-hook 'emacs-startup-hook (lambda () (message nil)))
;; Yellow comments: the code blocks' highlighting reads at video size.
(setq modus-themes-syntax '(yellow-comments))
(load-theme 'modus-vivendi t)

;;; init.el ends here
