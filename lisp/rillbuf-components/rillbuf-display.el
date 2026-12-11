;;; rillbuf-display.el --- Tabs, tables, accordions, steps, code  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Tabs and TabItem, Table and Col, Accordion and AccordionItem, Steps and
;; StepsItem, CodeBlock, MarkDownRenderer and Icon.
;;
;; Which tab is shown and which accordion sections are folded is the reader's
;; view of the answer, so Emacs keeps it (as it keeps folded cards); the
;; runtime never hears of it.  Code is fontified by the language's own major
;; mode, as Org does for source blocks, and its border has a button that copies
;; it to the kill ring.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'rillbuf-render)
(require 'rillbuf-markdown)

(declare-function rillbuf-redraw "rillbuf")
(declare-function rillbuf-cycle "rillbuf")

(defface rillbuf-tab '((t :inherit rillbuf-button))
  "A tab that is not shown: a button that shows it."
  :group 'rillbuf-faces)

(defface rillbuf-tab-selected '((t :inherit (bold underline)))
  "The tab shown."
  :group 'rillbuf-faces)

(defface rillbuf-table-header '((t :inherit bold))
  "Table column labels."
  :group 'rillbuf-faces)

(defface rillbuf-code-block '((t :inherit default))
  "Code in a CodeBlock, under the faces of its fontification."
  :group 'rillbuf-faces)

;;;; Boxes

(defun rillbuf--box (lines width &optional sunk top-mark)
  "LINES in a box WIDTH columns wide, square when SUNK, else rounded.
TOP-MARK goes into the top border after its corner."
  (let* ((inner (- width 4))
         (side (propertize "│" 'face 'rillbuf-border))
         (rule (lambda (left right &optional mark)
                 (let ((mark (or mark "")))
                   (concat (propertize left 'face 'rillbuf-border)
                           mark
                           (propertize (make-string (max 0 (- width 2 (string-width mark))) ?─)
                                       'face 'rillbuf-border)
                           (propertize right 'face 'rillbuf-border))))))
    (append (list (funcall rule (if sunk "┌" "╭") (if sunk "┐" "╮") top-mark))
            (mapcar (lambda (line) (concat side " " (rillbuf-pad line inner) " " side))
                    (or lines '("")))
            (list (funcall rule (if sunk "└" "╰") (if sunk "┘" "╯"))))))

;;;; Tabs

(defun rillbuf--tab-values (node)
  "The (VALUE . TRIGGER) of each TabItem of Tabs NODE."
  (delq nil (mapcar (lambda (item)
                      (when (rillbuf-node-p item)
                        (cons (rillbuf-text (rillbuf-prop item 'value))
                              (rillbuf-text (or (rillbuf-prop item 'trigger)
                                                (rillbuf-prop item 'value))))))
                    (rillbuf-children (rillbuf-prop node 'items)))))

(defun rillbuf--shown-tab (key values)
  "The value of the tab shown in the Tabs of KEY, among VALUES."
  (let ((picked (rillbuf-picked key)))
    (if (assoc picked values) picked (caar values))))

(defun rillbuf--push-tab (button)
  "Show the tab of BUTTON."
  (let ((data (button-get button 'rillbuf-data)))
    (rillbuf-pick (car data) (cdr data))
    (rillbuf-redraw)))

(defun rillbuf--item-content (node)
  "The content of TabItem or AccordionItem NODE, as a list of values."
  (rillbuf-children (rillbuf-prop node 'content)))

(rillbuf-define-component "Tabs" (node ctx)
  "A bar of tab names over the content of the tab shown.
RET or mouse-1 on a name shows that tab; ] and [ show the next or previous one."
  (let* ((key (rillbuf-node-key node))
         (values (rillbuf--tab-values node))
         (shown (rillbuf--shown-tab key values))
         (width (rillbuf-ctx-width ctx))
         (item (cl-find-if (lambda (i) (and (rillbuf-node-p i)
                                            (equal (rillbuf-text (rillbuf-prop i 'value)) shown)))
                           (rillbuf-children (rillbuf-prop node 'items))))
         (names (mapcar (lambda (v)
                          (if (equal (car v) shown)
                              (propertize (concat "[" (cdr v) "]") 'face 'rillbuf-tab-selected)
                            (rillbuf-button (cdr v) key
                                            :face 'rillbuf-tab
                                            :action #'rillbuf--push-tab
                                            :data (cons key (car v))
                                            :help (format "RET: show %s" (cdr v)))))
                        values)))
    (when values
      (rillbuf-mark-blocks
       (append
        (list (rillbuf-block (concat key "#bar")
                             (append (rillbuf-flow names width "  ")
                                     (list (propertize (make-string width ?─)
                                                       'face 'rillbuf-border)))
                             ctx))
        (when item
          (rillbuf-render-value (vconcat (rillbuf--item-content item)) ctx
                                (concat (rillbuf-node-key item) "/content"))))
       'rillbuf-tabs (cons key (mapcar #'car values))))))

(rillbuf-define-component "TabItem" (node ctx)
  "A tab drawn outside Tabs: its name as a heading, then its content."
  (let ((key (rillbuf-node-key node)))
    (cons (rillbuf-block (concat key "#trigger")
                         (rillbuf-wrap (propertize (rillbuf-text (rillbuf-prop node 'trigger))
                                                   'face 'rillbuf-heading)
                                       (rillbuf-ctx-width ctx))
                         ctx)
          (rillbuf-render-value (vconcat (rillbuf--item-content node)) ctx
                                (concat key "/content")))))

(defun rillbuf--step-tab (n)
  "Show the tab N places after the one shown, in the Tabs at or after point."
  (let* ((pos (if (get-text-property (point) 'rillbuf-tabs)
                  (point)
                (next-single-property-change (point) 'rillbuf-tabs)))
         (tabs (and pos (get-text-property pos 'rillbuf-tabs))))
    (unless tabs (user-error "No tabs here"))
    (let* ((key (car tabs))
           (values (cdr tabs))
           (shown (rillbuf--shown-tab key (mapcar #'list values)))
           (i (or (cl-position shown values :test #'equal) 0)))
      (rillbuf-pick key (nth (mod (+ i n) (length values)) values))
      (rillbuf-redraw)
      (when-let ((bar (gethash (concat key "#bar") rillbuf--block-table)))
        (goto-char (cadr bar))))))

(defun rillbuf-next-tab ()
  "Show the next tab of the tabs at point (or the next tabs below)."
  (interactive)
  (rillbuf--step-tab 1))

(defun rillbuf-previous-tab ()
  "Show the previous tab of the tabs at point (or the next tabs below)."
  (interactive)
  (rillbuf--step-tab -1))

;;;; Accordion

(defun rillbuf-toggle-fold (key)
  "Fold section KEY, or unfold it when folded, and draw the change."
  (rillbuf-set-folded key (not (rillbuf-folded-p key)))
  (rillbuf-redraw))

(defvar rillbuf-section-button-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    ;; TAB folds, as on a card, instead of moving to the next button.
    (define-key map (kbd "TAB") #'rillbuf-cycle)
    map)
  "Keymap of section titles that are buttons, such as an AccordionItem's.")

(defun rillbuf--push-fold (button)
  "Fold or unfold the section of BUTTON."
  (rillbuf-toggle-fold (button-get button 'rillbuf-data)))

(rillbuf-define-component "AccordionItem" (node ctx)
  "A section with a title line: TAB or RET on the title folds the content."
  (let* ((key (rillbuf-node-key node))
         (folded (rillbuf-folded-p key))
         (outer (rillbuf-ctx-derive ctx :section key))
         (inner (rillbuf-ctx-derive outer
                                    :width (- (rillbuf-ctx-width ctx) 2)
                                    :prefix (concat (rillbuf-ctx-prefix ctx) "  ")
                                    :folds (cons (rillbuf-fold-symbol key)
                                                 (rillbuf-ctx-folds ctx))))
         (title (rillbuf-text (rillbuf-prop node 'trigger))))
    (cons (rillbuf-block (concat key "#top")
                         (list (concat (propertize (if folded "▸ " "▾ ")
                                                   'face 'rillbuf-fold-indicator)
                                       (rillbuf-button title key
                                                       :face 'rillbuf-heading
                                                       :action #'rillbuf--push-fold
                                                       :keymap rillbuf-section-button-map
                                                       :data key
                                                       :help (if folded "RET: unfold" "RET: fold"))
                                       (if folded (propertize " ⋯" 'face 'rillbuf-subtle) "")))
                         outer)
          (rillbuf-render-value (vconcat (rillbuf--item-content node)) inner
                                (concat key "/content")))))

(rillbuf-define-component "Accordion" (node ctx)
  "Sections one under the other, each folded on its own."
  (rillbuf-render-value (rillbuf-prop node 'items) ctx (rillbuf-node-key node)))

;;;; Steps

(defun rillbuf--step-lines (number gutter title details last width)
  "Lines of step NUMBER: GUTTER columns for the number, TITLE, DETAILS.
Unless LAST, a line joins the details to the next step.  WIDTH is the room."
  (let* ((room (- width gutter 2))
         (pad (lambda (s) (concat (rillbuf-pad-left s gutter) "  "))))
    (append
     (let ((titles (rillbuf-wrap (propertize title 'face 'rillbuf-heading) room)))
       (cons (concat (funcall pad (propertize number 'face 'rillbuf-fold-indicator)) (car titles))
             (mapcar (lambda (l) (concat (funcall pad "") l)) (cdr titles))))
     (mapcar (lambda (l)
               (concat (funcall pad (if last "" (propertize "│" 'face 'rillbuf-border))) l))
             (if (string-empty-p details) nil (rillbuf-wrap (rillbuf-markdown details) room))))))

(rillbuf-define-component "Steps" (node ctx)
  "Numbered steps, each a title in bold and its details, joined by a line."
  (let* ((items (seq-filter #'rillbuf-node-p (rillbuf-children (rillbuf-prop node 'items))))
         (n (length items))
         (gutter (length (number-to-string n)))
         (i 0))
    (mapcar (lambda (item)
              (setq i (1+ i))
              (rillbuf-block (rillbuf-node-key item)
                             (rillbuf--step-lines (number-to-string i) gutter
                                                  (rillbuf-text (rillbuf-prop item 'title))
                                                  (rillbuf-text (rillbuf-prop item 'details))
                                                  (= i n) (rillbuf-ctx-width ctx))
                             ctx))
            items)))

(rillbuf-define-component "StepsItem" (node ctx)
  "A step drawn outside Steps."
  (list (rillbuf-block (rillbuf-node-key node)
                       (rillbuf--step-lines "•" 1 (rillbuf-text (rillbuf-prop node 'title))
                                            (rillbuf-text (rillbuf-prop node 'details))
                                            t (rillbuf-ctx-width ctx))
                       ctx)))

;;;; Table

(defun rillbuf--col-cells (col)
  "The cells of Col node COL, as a list of values."
  (let ((data (rillbuf-prop col 'data)))
    (if (vectorp data) (append data nil) (and data (list data)))))

(defun rillbuf--cell-lines (value width ctx)
  "Table cell VALUE as lines at most WIDTH columns wide in CTX."
  (if (or (rillbuf-node-p value) (vectorp value))
      (rillbuf-render-lines value width ctx)
    (rillbuf-wrap (rillbuf-markdown (rillbuf-text value)) width)))

(defun rillbuf--table-widths (naturals width gap)
  "Column widths from NATURALS, the widths wanted, within WIDTH.
Columns are GAP apart.  When the table is too wide, the widest columns give up
columns first, down to `rillbuf-min-column-width'."
  (let ((widths (copy-sequence naturals))
        (room (- width (* gap (1- (length naturals))))))
    (while (and (> (apply #'+ widths) room)
                (> (apply #'max widths) (min 6 rillbuf-min-column-width)))
      (let* ((top (apply #'max widths))
             (i (cl-position top widths)))
        (setf (nth i widths) (1- top))))
    widths))

(rillbuf-define-component "Table" (node ctx)
  "Columns of data under bold labels.
Number columns are right-aligned, cells may hold components, and a table too
wide for the window wraps its widest cells."
  (let* ((key (rillbuf-node-key node))
         (cols (seq-filter #'rillbuf-node-p (rillbuf-children (rillbuf-prop node 'columns))))
         (width (rillbuf-ctx-width ctx))
         (gap 3)
         (labels (mapcar (lambda (c) (rillbuf-text (rillbuf-prop c 'label))) cols))
         (cells (mapcar #'rillbuf--col-cells cols))
         (rows (apply #'max 0 (mapcar #'length cells)))
         (naturals (cl-mapcar
                    (lambda (label column)
                      (apply #'max (string-width label) 1
                             (mapcar (lambda (v) (rillbuf--lines-width (rillbuf--cell-lines v width ctx)))
                                     column)))
                    labels cells))
         (widths (rillbuf--table-widths naturals width gap))
         (numeric (mapcar (lambda (c)
                            (or (equal (rillbuf-prop c 'type) "number")
                                (let ((vs (delq nil (rillbuf--col-cells c))))
                                  (and vs (cl-every #'numberp vs)))))
                          cols))
         (sep (propertize " │ " 'face 'rillbuf-border))
         (line (lambda (columns)
                 ;; COLUMNS: one list of lines per column.
                 (let ((height (apply #'max 1 (mapcar #'length columns))))
                   (cl-loop for i below height
                            collect (string-trim-right
                                     (mapconcat
                                      #'identity
                                      (cl-mapcar (lambda (col w right)
                                                   (funcall (if right #'rillbuf-pad-left #'rillbuf-pad)
                                                            (or (nth i col) "") w))
                                                 columns widths numeric)
                                      sep)))))))
    (when cols
      (list (rillbuf-block
             key
             (append
              (funcall line (cl-mapcar (lambda (l w)
                                         (rillbuf-wrap (propertize l 'face 'rillbuf-table-header) w))
                                       labels widths))
              (list (propertize (mapconcat (lambda (w) (make-string w ?─)) widths "─┼─")
                                'face 'rillbuf-border))
              (cl-loop for r below rows
                       append (funcall line
                                       (cl-mapcar (lambda (column w)
                                                    (let ((v (nth r column)))
                                                      (and v (rillbuf--cell-lines v w ctx))))
                                                  cells widths))))
             ctx)))))

(rillbuf-define-component "Col" (node ctx)
  "A column drawn outside Table: its label in bold over its cells."
  (list (rillbuf-block (rillbuf-node-key node)
                       (cons (propertize (rillbuf-text (rillbuf-prop node 'label))
                                         'face 'rillbuf-table-header)
                             (mapcan (lambda (v) (rillbuf--cell-lines v (rillbuf-ctx-width ctx) ctx))
                                     (rillbuf--col-cells node)))
                       ctx)))

;;;; Code

(defcustom rillbuf-code-modes
  '(("js" . js-mode) ("javascript" . js-mode) ("jsx" . js-mode) ("ts" . js-mode)
    ("typescript" . js-mode) ("tsx" . js-mode) ("json" . js-json-mode)
    ("py" . python-mode) ("python" . python-mode)
    ("sh" . sh-mode) ("bash" . sh-mode) ("shell" . sh-mode) ("zsh" . sh-mode)
    ("console" . sh-mode)
    ("elisp" . emacs-lisp-mode) ("emacs-lisp" . emacs-lisp-mode) ("lisp" . lisp-mode)
    ("c" . c-mode) ("cpp" . c++-mode) ("c++" . c++-mode) ("java" . java-mode)
    ("html" . mhtml-mode) ("xml" . nxml-mode) ("css" . css-mode) ("sql" . sql-mode)
    ("ruby" . ruby-mode) ("rb" . ruby-mode) ("perl" . perl-mode) ("lua" . lua-mode)
    ("go" . go-mode) ("rust" . rust-mode) ("yaml" . yaml-mode) ("toml" . conf-toml-mode)
    ("ini" . conf-mode) ("diff" . diff-mode) ("makefile" . makefile-mode)
    ("tex" . latex-mode) ("latex" . latex-mode) ("markdown" . markdown-mode))
  "Major modes that fontify CodeBlock languages, by lower-case language name.
Other languages try LANGUAGE-mode; a mode that is not installed leaves the code
plain."
  :type '(alist :key-type string :value-type function)
  :group 'rillbuf)

(defvar rillbuf--fontified (make-hash-table :test #'equal)
  "Fontified code by (LANGUAGE . CODE), so a redraw does not fontify again.")

(defun rillbuf--code-mode (language)
  "The major mode for LANGUAGE, or nil."
  (let* ((lang (downcase (string-trim language)))
         (mode (or (cdr (assoc lang rillbuf-code-modes))
                   (intern-soft (concat lang "-mode")))))
    (and mode (fboundp mode) mode)))

(defun rillbuf-fontify-code (code language)
  "CODE with the faces LANGUAGE's major mode gives it, tabs expanded."
  (let ((cache-key (cons language code)))
    (or (gethash cache-key rillbuf--fontified)
        (let* ((mode (rillbuf--code-mode language))
              (result
               (with-temp-buffer
                 (insert code)
                 (untabify (point-min) (point-max))
                 (let ((plain (buffer-string)))
                   (condition-case nil
                       (progn
                         (when mode
                           (delay-mode-hooks (funcall mode))
                           (font-lock-ensure)
                           ;; Fontification sets `face' or `font-lock-face'.
                           (let ((pos (point-min)))
                             (while (< pos (point-max))
                               (let ((next (next-single-property-change pos 'font-lock-face nil
                                                                        (point-max)))
                                     (face (get-text-property pos 'font-lock-face)))
                                 (when face (put-text-property pos next 'face face))
                                 (setq pos next)))))
                         (let ((text (buffer-string)))
                           (set-text-properties 0 (length text) nil plain)
                           (let ((pos 0))
                             (while (< pos (length text))
                               (let ((next (next-single-property-change pos 'face text
                                                                        (length text)))
                                     (face (get-text-property pos 'face text)))
                                 (when face (put-text-property pos next 'face face plain))
                                 (setq pos next))))
                           plain))
                     (error plain))))))
          (when (> (hash-table-count rillbuf--fontified) 200) (clrhash rillbuf--fontified))
          (puthash cache-key result rillbuf--fontified)))))

(defun rillbuf--code-lines (code width)
  "Lines of CODE, each cut into pieces at most WIDTH columns wide."
  (mapcan (lambda (line)
            (if (<= (string-width line) width)
                (list line)
              (let (pieces)
                (while (> (string-width line) width)
                  (let ((piece (truncate-string-to-width line width)))
                    (push piece pieces)
                    (setq line (substring line (length piece)))))
                (push line pieces)
                (nreverse pieces))))
          (split-string (string-trim-right code "\n+") "\n")))

(defun rillbuf--copy-code (button)
  "Copy the code of BUTTON to the kill ring."
  (kill-new (button-get button 'rillbuf-data))
  (message "rillbuf: code copied"))

(defun rillbuf--code-box (key code language width ctx)
  "The lines of CODE in LANGUAGE, boxed WIDTH wide, for block KEY in CTX.
Plain while CTX is streaming; fontified by its major mode once done."
  (let* ((text (if (rillbuf-ctx-streaming ctx)
                   (replace-regexp-in-string "\t" "        " code)
                 (rillbuf-fontify-code code language)))
         (label (if (string-empty-p language) "" (concat " " language " ")))
         (copy (rillbuf-button "copy" key
                               :action #'rillbuf--copy-code
                               :data (substring-no-properties code)
                               :help "RET: copy the code to the kill ring"))
         (mark (concat (propertize (concat "─" label) 'face 'rillbuf-border)
                       (propertize (make-string (max 1 (- width 10 (string-width label))) ?─)
                                   'face 'rillbuf-border)
                       " " copy " ")))
    (rillbuf--box (mapcar (lambda (l) (rillbuf-face l 'rillbuf-code-block))
                          (rillbuf--code-lines text (- width 4)))
                  width t mark)))

(rillbuf-define-component "CodeBlock" (node ctx)
  "Code in a box, fontified by the language's major mode as in Org.
\"copy\" in the border puts the code in the kill ring."
  (let ((key (rillbuf-node-key node)))
    (list (rillbuf-block key
                         (rillbuf--code-box key
                                            (rillbuf-text (rillbuf-prop node 'codeString))
                                            (rillbuf-text (rillbuf-prop node 'language))
                                            (rillbuf-ctx-width ctx) ctx)
                         ctx))))

;;;; Markdown

(defun rillbuf--markdown-parts (text)
  "TEXT split at fenced code: a list of (text . STRING) and (code LANG . STRING)."
  (let ((start 0) parts)
    (while (string-match "^```[ \t]*\\([^`\n]*\\)\n\\(\\(?:.*\n\\)*?\\)\\(?:```[ \t]*$\\|\\'\\)"
                         text start)
      (let ((lang (string-trim (match-string 1 text)))
            (code (match-string 2 text))
            (end (match-end 0)))
        (when (> (match-beginning 0) start)
          (push (cons 'text (substring text start (match-beginning 0))) parts))
        (push (cons 'code (cons lang code)) parts)
        (setq start end)))
    (when (< start (length text))
      (push (cons 'text (substring text start)) parts))
    (nreverse parts)))

(defun rillbuf-markdown-lines (text width key ctx)
  "Lines of Markdown TEXT, WIDTH wide, with fenced code boxed, for KEY in CTX."
  (let ((i 0))
    (mapcan (lambda (part)
              (setq i (1+ i))
              (if (eq (car part) 'text)
                  (let ((s (string-trim (cdr part) "\n+" "\n+")))
                    (unless (string-empty-p s) (rillbuf-wrap (rillbuf-markdown s) width)))
                (rillbuf--code-box (format "%s#code%d" key i) (cddr part) (cadr part)
                                   width ctx)))
            (rillbuf--markdown-parts text))))

(rillbuf-define-component "MarkDownRenderer" (node ctx)
  "Markdown drawn with faces and links, and fenced code boxed and fontified.
Variant \"card\" draws a rounded box around it and \"sunk\" a square one."
  (let* ((key (rillbuf-node-key node))
         (variant (rillbuf-prop node 'variant))
         (boxed (member variant '("card" "sunk")))
         (width (rillbuf-ctx-width ctx))
         (lines (rillbuf-markdown-lines (rillbuf-text (rillbuf-prop node 'textMarkdown))
                                        (if boxed (- width 4) width) key ctx)))
    (list (rillbuf-block key
                         (if boxed (rillbuf--box lines width (equal variant "sunk")) lines)
                         ctx))))

;;;; Icons

(defcustom rillbuf-icons
  '(("check" . "✓") ("circle-check" . "✓") ("check-circle" . "✓") ("circle-check-big" . "✓")
    ("x" . "✗") ("circle-x" . "✗") ("x-circle" . "✗") ("ban" . "⊘")
    ("triangle-alert" . "⚠") ("alert-triangle" . "⚠") ("circle-alert" . "!")
    ("alert-circle" . "!") ("info" . "ℹ") ("circle-help" . "?") ("help-circle" . "?")
    ("star" . "★") ("heart" . "♥") ("thumbs-up" . "+1") ("thumbs-down" . "-1")
    ("arrow-right" . "→") ("arrow-left" . "←") ("arrow-up" . "↑") ("arrow-down" . "↓")
    ("chevron-right" . "›") ("chevron-left" . "‹") ("chevron-up" . "˄") ("chevron-down" . "˅")
    ("trending-up" . "↗") ("trending-down" . "↘") ("external-link" . "↗")
    ("plus" . "+") ("minus" . "−") ("equal" . "=") ("percent" . "%")
    ("clock" . "◷") ("timer" . "◷") ("hourglass" . "⧗") ("calendar" . "▦")
    ("mail" . "✉") ("phone" . "☎") ("message-circle" . "✎") ("pencil" . "✎") ("edit" . "✎")
    ("settings" . "⚙") ("cog" . "⚙") ("search" . "⌕") ("home" . "⌂") ("house" . "⌂")
    ("flag" . "⚑") ("bookmark" . "⚑") ("tag" . "#") ("hash" . "#") ("link" . "⛓")
    ("user" . "☺") ("users" . "☺☺") ("lock" . "⚿") ("key" . "⚿") ("shield" . "⛨")
    ("sun" . "☀") ("moon" . "☾") ("cloud" . "☁") ("umbrella" . "☂") ("snowflake" . "❄")
    ("music" . "♪") ("map-pin" . "⌖") ("globe" . "◍") ("zap" . "ϟ") ("flame" . "♨")
    ("dollar-sign" . "$") ("euro" . "€") ("circle" . "○") ("square" . "□")
    ("menu" . "☰") ("list" . "☰") ("file" . "▤") ("file-text" . "▤") ("folder" . "▭")
    ("package" . "▣") ("box" . "▣") ("code" . "</>") ("terminal" . ">_")
    ("bell" . "♫") ("gift" . "▣") ("trophy" . "♛") ("crown" . "♛") ("sparkles" . "✦")
    ("rocket" . "↟") ("activity" . "∿") ("bar-chart" . "▇") ("chart-bar" . "▇")
    ("pie-chart" . "◔") ("chart-pie" . "◔") ("line-chart" . "∿") ("chart-line" . "∿"))
  "Text for lucide icon names; other names are drawn as a bullet."
  :type '(alist :key-type string :value-type string)
  :group 'rillbuf)

(defun rillbuf-icon-string (name)
  "Lucide icon NAME as text (see `rillbuf-icons'), its name on hover."
  (propertize (or (cdr (assoc name rillbuf-icons)) "•") 'help-echo name))

(rillbuf-define-component "Icon" (node ctx)
  "A lucide icon as a character (see `rillbuf-icons'); its name on hover."
  (list (rillbuf-block (rillbuf-node-key node)
                       (list (rillbuf-face (rillbuf-icon-string
                                            (rillbuf-text (rillbuf-prop node 'name)))
                                           'rillbuf-info))
                       ctx)))

(provide 'rillbuf-display)
;;; rillbuf-display.el ends here
