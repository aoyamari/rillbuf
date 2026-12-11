;;; rillbuf-render.el --- Draw OpenUI trees as text  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Rendering has two steps.
;;
;; 1. Components turn a node of the wire tree (docs/protocol.md) into *blocks*.
;;    A block is (KEY . TEXT): TEXT is whole lines, ending in a newline, and
;;    KEY is stable across frames (node keys come from the bridge).  Containers
;;    such as Stack and Card return their children's blocks, between their own
;;    (a Card's top and bottom borders).  Leaves return one block.
;;    Side-by-side layouts draw their children into lines and return one block.
;;
;; 2. `rillbuf-render-blocks' brings the buffer to a new list of blocks.  Each
;;    block starts at a marker, and only blocks whose text changed are
;;    rewritten.  So a streamed answer grows in place: unchanged blocks, point
;;    and window starts stay where they are.
;;
;; Components are plain functions registered with `rillbuf-define-component'.

;;; Code:

(require 'button)
(require 'cl-lib)
(require 'subr-x)

(defgroup rillbuf nil
  "OpenUI Lang answers rendered natively in Emacs buffers."
  :group 'applications
  :prefix "rillbuf-")

(defgroup rillbuf-faces nil
  "Faces used by rillbuf."
  :group 'rillbuf
  :group 'faces)

(defcustom rillbuf-max-width 100
  "Widest a rendered answer gets, in columns, however wide its window."
  :type 'integer)

(defcustom rillbuf-min-column-width 14
  "Narrowest column of a side-by-side layout before it wraps to a new row."
  :type 'integer)

(defcustom rillbuf-open-url-function #'browse-url
  "Function that opens a URL: an @OpenUrl action, or a link in text."
  :type 'function)

(defvar rillbuf-fixed-width nil
  "When non-nil, render this many columns wide, whatever the window.
For tests and recordings.")

(defvar-local rillbuf-action-function #'ignore
  "Function called with (KEY PROP) when a rendered button is pushed.
KEY is the node key from the bridge and PROP the action prop's name.")

(defvar-local rillbuf-input-function #'ignore
  "Function called with (KEY VALUE) when the user sets a form field.
KEY is the field node's key; VALUE is JSON-ready (see `rillbuf--json-value').")

;;;; Faces

(defface rillbuf-heading '((t :inherit bold))
  "Titles: card headers, inline headers, list item titles.")

(defface rillbuf-subtle '((t :inherit shadow))
  "Secondary text: subtitles, descriptions, small text.")

(defface rillbuf-large '((t :inherit bold :height 1.25))
  "Large text (taller in graphical frames).")

(defface rillbuf-border '((t :inherit shadow))
  "Card borders and separators.")

(defface rillbuf-fold-indicator '((t :inherit (bold rillbuf-border)))
  "The fold arrow of a card.")

(defface rillbuf-button
  '((((type x w32 ns haiku pgtk)) :inherit custom-button)
    ;; On a terminal custom-button has no attributes: use the link color.
    (t :inherit link :underline nil))
  "Buttons: raised in graphical frames, colored on terminals.")

(defface rillbuf-button-primary '((t :inherit (bold rillbuf-button)))
  "Primary buttons.")

(defface rillbuf-button-tertiary '((t :inherit link))
  "Tertiary buttons, drawn as links.")

(defface rillbuf-button-destructive '((t :inherit (error rillbuf-button)))
  "Destructive buttons.")

(defface rillbuf-button-disabled '((t :inherit shadow))
  "Buttons while the answer is still streaming.")

(defface rillbuf-tag '((t :inherit shadow :inverse-video t))
  "Neutral tags.")

(defface rillbuf-tag-info '((t :inherit font-lock-keyword-face :inverse-video t))
  "Info tags.")

(defface rillbuf-tag-success '((t :inherit success :inverse-video t))
  "Success tags.")

(defface rillbuf-tag-warning '((t :inherit warning :inverse-video t))
  "Warning tags.")

(defface rillbuf-tag-danger '((t :inherit error :inverse-video t))
  "Danger tags.")

(defface rillbuf-info '((t :inherit font-lock-keyword-face))
  "Info callouts.")

(defface rillbuf-diagnostic '((t :inherit (italic warning)))
  "Diagnostics: unsupported components, problems found at the end.")

;;;; Wire tree access

(defsubst rillbuf-node-p (value)
  "Non-nil when VALUE is a component node of the wire tree."
  (and (consp value) (consp (car value)) (assq '$component value) t))

(defsubst rillbuf-node-type (node)
  "The component name of NODE, such as \"Card\"."
  (alist-get '$component node))

(defsubst rillbuf-node-key (node)
  "The stable key of NODE (docs/protocol.md)."
  (alist-get 'key node))

(defsubst rillbuf-node-field (node)
  "The field state of NODE, or nil: an alist of name, form, binding, value."
  (alist-get 'field node))

(defun rillbuf-prop (node prop)
  "The value of NODE's prop PROP (a symbol).
A binding (`{\"$binding\": ..., \"value\": ...}') reads as its current value."
  (let ((v (alist-get prop (alist-get 'props node))))
    (if (and (consp v) (consp (car v)) (assq '$binding v))
        (alist-get 'value v)
      v)))

(defun rillbuf-prop-raw (node prop)
  "The value of NODE's prop PROP as sent, bindings included."
  (alist-get prop (alist-get 'props node)))

(defun rillbuf-children (value)
  "VALUE as a list of child values.
A vector gives its elements without nulls; any other non-nil VALUE is one child."
  (cond ((vectorp value) (delq nil (append value nil)))
        ((null value) nil)
        (t (list value))))

(defun rillbuf-action-p (value)
  "Non-nil when VALUE is an action from the wire tree."
  (and (consp value) (consp (car value)) (assq '$action value) t))

(defun rillbuf-action-summary (value)
  "A one-line description of action VALUE, such as \"OpenUrl https://...\"."
  (when (rillbuf-action-p value)
    (mapconcat (lambda (step)
                 (string-join (cons (alist-get 'action step)
                                    (mapcar #'rillbuf-text (alist-get 'args step)))
                              " "))
               (alist-get '$action value) ", then ")))

;;;; Text helpers

(defun rillbuf--format-number (n)
  "N as text: whole numbers without a decimal point, others to 4 decimals."
  (cond ((integerp n) (number-to-string n))
        ((and (= n (fround n)) (< (abs n) 1e15)) (format "%d" (round n)))
        (t (let ((s (format "%.4f" n)))
             (replace-regexp-in-string "\\.?0+\\'" "" s)))))

(defun rillbuf-text (value)
  "VALUE as display text."
  (cond ((null value) "")
        ((stringp value) value)
        ((eq value t) "true")
        ((numberp value) (rillbuf--format-number value))
        ((vectorp value) (mapconcat #'rillbuf-text value ", "))
        ((rillbuf-node-p value) (format "<%s>" (rillbuf-node-type value)))
        ((rillbuf-action-p value) (rillbuf-action-summary value))
        ((consp value)
         (mapconcat (lambda (cell) (format "%s: %s" (car cell) (rillbuf-text (cdr cell))))
                    value ", "))
        (t (format "%s" value))))

(defun rillbuf-truncate (string width)
  "STRING cut to WIDTH columns, with an ellipsis when it was cut."
  (if (<= (string-width string) width)
      string
    (truncate-string-to-width string (max 0 width) nil nil "…")))

(defun rillbuf-pad (string width)
  "STRING cut or padded with spaces to exactly WIDTH columns."
  (let* ((s (rillbuf-truncate string width))
         (gap (- width (string-width s))))
    (if (> gap 0) (concat s (make-string gap ?\s)) s)))

(defun rillbuf-pad-left (string width)
  "STRING cut or padded on the left to exactly WIDTH columns."
  (let* ((s (rillbuf-truncate string width))
         (gap (- width (string-width s))))
    (if (> gap 0) (concat (make-string gap ?\s) s) s)))

(defun rillbuf-wrap (text width)
  "TEXT broken into lines of at most WIDTH columns, at spaces where possible.
Newlines in TEXT start new lines.  Text properties are kept."
  (let ((width (max 1 width))
        lines)
    (dolist (para (split-string text "\n"))
      (if (<= (string-width para) width)
          (push para lines)
        (let ((line ""))
          (dolist (word (split-string para " +" t))
            ;; A word wider than a line is cut into line-wide pieces.
            (while (> (string-width word) width)
              (unless (string-empty-p line) (push line lines) (setq line ""))
              (let ((piece (truncate-string-to-width word width)))
                (push piece lines)
                (setq word (substring word (length piece)))))
            (cond ((string-empty-p line) (setq line word))
                  ((<= (+ (string-width line) 1 (string-width word)) width)
                   (setq line (concat line " " word)))
                  (t (push line lines) (setq line word))))
          (unless (string-empty-p line) (push line lines)))))
    (nreverse lines)))

(defun rillbuf-face (string face)
  "STRING with FACE added under any faces it already has."
  (let ((s (copy-sequence string)))
    (add-face-text-property 0 (length s) face t s)
    s))

;;;; Context and blocks

(cl-defstruct (rillbuf-ctx (:constructor rillbuf-ctx-create)
                           (:copier rillbuf-ctx-copy))
  "Where a node is drawn."
  (width 80 :documentation "Columns available for the node's content.")
  (prefix "" :documentation "Text before each line (enclosing card borders).")
  (suffix "" :documentation "Text after each line; lines are then padded.")
  (folds nil :documentation "Fold symbols of the enclosing cards.")
  (section nil :documentation "Key of the innermost enclosing card.")
  (streaming nil :documentation "Non-nil while the answer is still streaming.")
  (inline nil :documentation "Non-nil inside a side-by-side layout.")
  (height nil :documentation "Lines a card in a row stretches to, or nil."))

(defun rillbuf-ctx-derive (ctx &rest changes)
  "A copy of CTX with CHANGES, a plist of slot keywords and values."
  (let ((new (rillbuf-ctx-copy ctx)))
    (while changes
      (let ((slot (pop changes)) (value (pop changes)))
        (pcase slot
          (:width (setf (rillbuf-ctx-width new) (max 1 value)))
          (:prefix (setf (rillbuf-ctx-prefix new) value))
          (:suffix (setf (rillbuf-ctx-suffix new) value))
          (:folds (setf (rillbuf-ctx-folds new) value))
          (:section (setf (rillbuf-ctx-section new) value))
          (:inline (setf (rillbuf-ctx-inline new) value))
          (:height (setf (rillbuf-ctx-height new) value))
          (_ (error "Unknown context slot %s" slot)))))
    new))

(defun rillbuf-block (key lines ctx)
  "One block named KEY holding LINES (strings without newlines), framed by CTX.
Each line gets CTX's prefix and suffix.  With a suffix, lines are padded to
CTX's width."
  (let* ((width (rillbuf-ctx-width ctx))
         (prefix (rillbuf-ctx-prefix ctx))
         (suffix (rillbuf-ctx-suffix ctx))
         (text (mapconcat (lambda (line)
                            (concat prefix
                                    (if (string-empty-p suffix)
                                        (rillbuf-truncate line width)
                                      (rillbuf-pad line width))
                                    suffix "\n"))
                          (or lines '("")) "")))
    (add-text-properties 0 (length text) (list 'rillbuf-block key) text)
    (when (rillbuf-ctx-section ctx)
      (add-text-properties 0 (length text) (list 'rillbuf-section (rillbuf-ctx-section ctx)) text))
    (when (rillbuf-ctx-folds ctx)
      (add-text-properties 0 (length text) (list 'invisible (rillbuf-ctx-folds ctx)) text))
    (cons key text)))

;;;; Components

(defvar rillbuf-components (make-hash-table :test #'equal)
  "Renderers by component name.
Each is a function of (NODE CTX) returning a list of blocks, as made by
`rillbuf-block'.")

(defmacro rillbuf-define-component (type arglist docstring &rest body)
  "Define the renderer of component TYPE, a string such as \"Card\".
The function is named rillbuf-component-TYPE.  ARGLIST is (NODE CTX); BODY
returns a list of blocks.  DOCSTRING describes how the component looks."
  (declare (indent 3) (doc-string 3))
  (let ((fn (intern (format "rillbuf-component-%s" type))))
    `(progn
       (defun ,fn ,arglist ,docstring ,@body)
       (puthash ,type #',fn rillbuf-components)
       #',fn)))

(defun rillbuf-render-value (value ctx key)
  "The blocks of VALUE drawn in CTX: a node, a vector of values, or a scalar.
KEY names the block of a scalar."
  (cond ((null value) nil)
        ((rillbuf-node-p value) (rillbuf-render-node value ctx))
        ((vectorp value)
         (let ((i -1))
           (mapcan (lambda (v) (setq i (1+ i)) (rillbuf-render-value v ctx (format "%s/%d" key i)))
                   (append value nil))))
        (t (list (rillbuf-block key (rillbuf-wrap (rillbuf-text value) (rillbuf-ctx-width ctx))
                                ctx)))))

(defun rillbuf-render-node (node ctx)
  "The blocks of NODE drawn in CTX.
An unknown component is shown as a diagnostic, and a renderer error never
escapes."
  (let ((fn (gethash (rillbuf-node-type node) rillbuf-components)))
    (condition-case err
        (if fn
            (funcall fn node ctx)
          (rillbuf--diagnostic-block node ctx (format "[unsupported: %s]"
                                                      (rillbuf-node-type node))))
      (error
       ;; Half-received props may trip a renderer while streaming: draw nothing
       ;; until the end.
       (unless (rillbuf-ctx-streaming ctx)
         (rillbuf--diagnostic-block
          node ctx (format "[%s failed to render: %s]" (rillbuf-node-type node)
                           (error-message-string err))))))))

(defun rillbuf--diagnostic-block (node ctx text)
  "A block for NODE showing TEXT in CTX as a diagnostic."
  (list (rillbuf-block (rillbuf-node-key node)
                       (rillbuf-wrap (propertize text 'face 'rillbuf-diagnostic)
                                     (rillbuf-ctx-width ctx))
                       ctx)))

(defun rillbuf-render-lines (value width ctx)
  "VALUE drawn WIDTH columns wide, as a list of lines without newlines.
For side-by-side layouts: no borders from CTX, no folding."
  (let* ((sub (rillbuf-ctx-derive ctx :width width :prefix "" :suffix "" :folds nil
                                  :section nil :inline t))
         (text (mapconcat #'cdr (rillbuf-render-value value sub "inline") "")))
    (unless (string-empty-p text)
      (split-string (substring text 0 -1) "\n"))))

(defun rillbuf-columns (columns widths gap)
  "Lines that put COLUMNS side by side; each column is a list of lines.
WIDTHS gives each column's width; GAP spaces separate the columns, and short
columns are padded with blank lines."
  (let ((height (apply #'max 0 (mapcar #'length columns)))
        (sep (make-string gap ?\s))
        lines)
    (dotimes (i height)
      (push (string-trim-right
             (mapconcat #'identity
                        (cl-mapcar (lambda (col w) (rillbuf-pad (or (nth i col) "") w))
                                   columns widths)
                        sep))
            lines))
    (nreverse lines)))

(defun rillbuf-gap-columns (gap)
  "Spaces between side-by-side children for Stack GAP."
  (pcase gap ("none" 0) ((or "xs" "s") 1) ((or "l" "xl" "2xl") 3) (_ 2)))

(defun rillbuf--lines-width (lines)
  "The width of the widest of LINES."
  (apply #'max 0 (mapcar #'string-width lines)))

(defun rillbuf--row-widths (naturals width gap)
  "Column widths for children whose NATURALS widths are given, in WIDTH columns.
As in a CSS flex row: a child narrower than WIDTH keeps its natural width, and
the children that fill the width (cards, tables) share what is left.  Nil when
the row does not fit."
  (let* ((n (length naturals))
         (room (- width (* gap (1- n))))
         (fixed (apply #'+ (mapcar (lambda (w) (if (< w width) w 0)) naturals)))
         (flexible (cl-count-if (lambda (w) (>= w width)) naturals))
         (share (and (> flexible 0) (/ (- room fixed) flexible))))
    (cond ((> fixed room) nil)
          ((= flexible 0) naturals)
          ((< share rillbuf-min-column-width) nil)
          (t (mapcar (lambda (w) (if (< w width) w share)) naturals)))))

(defun rillbuf--boxed-p (value)
  "Non-nil when VALUE is a Card drawn with a box."
  (and (rillbuf-node-p value)
       (equal (rillbuf-node-type value) "Card")
       (not (equal (rillbuf-prop value 'variant) "clear"))))

(defun rillbuf--row-cells (children widths ctx)
  "The lines of each of CHILDREN at its width in WIDTHS, for one row in CTX.
Boxed cards stretch to the row's height, as items of a CSS flex row do."
  (let* ((cells (cl-mapcar (lambda (c w) (rillbuf-render-lines c w ctx)) children widths))
         (height (apply #'max 0 (mapcar #'length cells))))
    (cl-mapcar (lambda (c w cell)
                 (if (and (rillbuf--boxed-p c) (< (length cell) height))
                     (rillbuf-render-lines c w (rillbuf-ctx-derive ctx :height height))
                   cell))
               children widths cells)))

(defun rillbuf-row-lines (children ctx gap)
  "Lines that lay CHILDREN out side by side in CTX's width, GAP spaces apart.
Content-sized children keep their width and the others share the rest; when the
row does not fit, it wraps into more rows of equal columns."
  (let* ((width (rillbuf-ctx-width ctx))
         (naturals (mapcar (lambda (c) (rillbuf--lines-width (rillbuf-render-lines c width ctx)))
                           children))
         (widths (and children (rillbuf--row-widths naturals width gap))))
    (if widths
        (rillbuf-columns (rillbuf--row-cells children widths ctx) widths gap)
      ;; Wrap: as many equal columns per row as fit.
      (let* ((n (length children))
             (per-row (max 1 (min n (/ (+ width gap) (+ rillbuf-min-column-width gap)))))
             ;; Every row uses the same column width, as a grid.
             (col-width (max 1 (/ (- width (* gap (1- per-row))) per-row)))
             lines)
        (while children
          (let* ((row (cl-subseq children 0 (min per-row (length children))))
                 (k (length row)))
            (setq children (nthcdr k children))
            (when lines (push "" lines))
            (dolist (line (rillbuf-columns
                           (rillbuf--row-cells row (make-list k col-width) ctx)
                           (make-list k col-width) gap))
              (push line lines))))
        (nreverse lines)))))

(defun rillbuf-flow (items width &optional sep)
  "Lines that pack ITEMS (strings) left to right, at most WIDTH columns each.
SEP (default one space) separates items on a line."
  (let ((sep (or sep " "))
        lines line)
    (dolist (item items)
      (cond ((null line) (setq line item))
            ((<= (+ (string-width line) (string-width sep) (string-width item)) width)
             (setq line (concat line sep item)))
            (t (push line lines) (setq line item))))
    (when line (push line lines))
    (nreverse lines)))

(defvar rillbuf-spaced-types '("Callout" "TextCallout" "Table" "CodeBlock" "BarChart"
                                "HorizontalBarChart" "LineChart" "PieChart" "Steps"
                                "Accordion" "Tabs" "Form")
  "Components that get a blank line when one follows another in a column.
The left bars of callouts would otherwise run together into one, and tables,
charts and code would read as one block.")

(defun rillbuf--spaced-p (value)
  "Non-nil when VALUE is a node of `rillbuf-spaced-types'."
  (and (rillbuf-node-p value) (member (rillbuf-node-type value) rillbuf-spaced-types)))

(defun rillbuf-render-column (key children ctx gap)
  "The blocks of CHILDREN one under the other in CTX.
GAP is the Stack gap name; the large gaps put a blank line between children.
KEY names the gap blocks."
  (let ((blank (member gap '("l" "xl" "2xl")))
        (i 0)
        previous
        blocks)
    (dolist (child children)
      (let ((child-blocks (rillbuf-render-value child ctx (format "%s/%d" key i))))
        (when (and blocks child-blocks
                   (or blank (and (rillbuf--spaced-p previous) (rillbuf--spaced-p child))))
          (push (rillbuf-block (format "%s#gap%d" key i) nil ctx) blocks))
        (when child-blocks
          (dolist (b child-blocks) (push b blocks))
          (setq previous child))
        (setq i (1+ i))))
    (nreverse blocks)))

;;;; Folding

(defvar rillbuf--fold-obarray (obarray-make)
  "Fold symbols live here, not in the global obarray.")

(defvar-local rillbuf--folded nil
  "Hash table of the section keys folded in this buffer.")

(defvar-local rillbuf--picked nil
  "Hash table from the key of a Tabs node to the value of the tab shown.")

(defvar-local rillbuf--touched nil
  "Hash table of the keys of the fields the reader has set or tried to send.")

(defun rillbuf-fold-symbol (key)
  "The `invisible' symbol that hides the body of section KEY."
  (intern (concat "fold:" key) rillbuf--fold-obarray))

(defun rillbuf-folded-p (key)
  "Non-nil when section KEY is folded."
  (and rillbuf--folded (gethash key rillbuf--folded)))

(defun rillbuf-set-folded (key folded)
  "Fold section KEY when FOLDED is non-nil, else unfold it."
  (unless rillbuf--folded (setq rillbuf--folded (make-hash-table :test #'equal)))
  (let ((sym (rillbuf-fold-symbol key)))
    (if folded
        (progn (puthash key t rillbuf--folded) (add-to-invisibility-spec sym))
      (remhash key rillbuf--folded)
      (remove-from-invisibility-spec sym))))

(defun rillbuf-clear-folds ()
  "Unfold every section, and forget which tabs were picked."
  (when rillbuf--folded
    (maphash (lambda (key _) (remove-from-invisibility-spec (rillbuf-fold-symbol key)))
             rillbuf--folded)
    (clrhash rillbuf--folded))
  (when rillbuf--picked (clrhash rillbuf--picked))
  (when rillbuf--touched (clrhash rillbuf--touched)))

;;;; View state: what the reader picked, kept by Emacs (not the runtime)

(defun rillbuf-picked (key)
  "The value picked in the Tabs of KEY, or nil."
  (and rillbuf--picked (gethash key rillbuf--picked)))

(defun rillbuf-pick (key value)
  "Show tab VALUE in the Tabs of KEY."
  (unless rillbuf--picked (setq rillbuf--picked (make-hash-table :test #'equal)))
  (puthash key value rillbuf--picked))

(defun rillbuf-touched-p (key)
  "Non-nil when the reader has set the field of KEY or tried to send its form."
  (and rillbuf--touched (gethash key rillbuf--touched)))

(defun rillbuf-touch (key)
  "Note that the reader has set the field of KEY or tried to send its form."
  (unless rillbuf--touched (setq rillbuf--touched (make-hash-table :test #'equal)))
  (puthash key t rillbuf--touched))

(defun rillbuf-walk-nodes (value fn)
  "Call FN on each node in wire VALUE, parents before their children."
  (cond ((rillbuf-node-p value)
         (funcall fn value)
         (dolist (cell (alist-get 'props value)) (rillbuf-walk-nodes (cdr cell) fn)))
        ((vectorp value) (mapc (lambda (v) (rillbuf-walk-nodes v fn)) value))
        ((and (consp value) (consp (car value)))
         (dolist (cell value) (rillbuf-walk-nodes (cdr cell) fn)))))

(defun rillbuf-mark-blocks (blocks prop value)
  "Put text property PROP with VALUE on BLOCKS where PROP is not set yet.
So an inner component's mark wins over the one around it."
  (dolist (b blocks blocks)
    (let ((text (cdr b)) (pos 0))
      (while (< pos (length text))
        (let ((next (next-single-property-change pos prop text (length text))))
          (unless (get-text-property pos prop text)
            (put-text-property pos next prop value text))
          (setq pos next))))))

;;;; Buttons

(defun rillbuf--push-button (button)
  "Run the action of rendered BUTTON."
  (funcall rillbuf-action-function
           (button-get button 'rillbuf-key)
           (or (button-get button 'rillbuf-prop) "action")))

(defun rillbuf-button (label key &rest props)
  "LABEL as a button that runs the action of node KEY.
PROPS: :face, :prop (the action prop, default \"action\"), :help (the
help-echo text), :disabled (draw LABEL as inactive text), :action (a function
of the button to call instead of running the node's action), :data (kept as
the button's `rillbuf-data' property for that function), :keymap (instead of
`button-map')."
  (let ((face (or (plist-get props :face) 'rillbuf-button)))
    (if (plist-get props :disabled)
        (propertize label 'face 'rillbuf-button-disabled
                    'help-echo "Available when the answer has finished streaming")
      (propertize label
                  'face face
                  'button t
                  'category 'rillbuf-button
                  'action (or (plist-get props :action) #'rillbuf--push-button)
                  'rillbuf-data (plist-get props :data)
                  'follow-link t
                  'mouse-face 'highlight
                  'keymap (or (plist-get props :keymap) button-map)
                  'help-echo (or (plist-get props :help) "RET or mouse-1: run")
                  'rillbuf-key key
                  'rillbuf-prop (or (plist-get props :prop) "action")))))

;;;; Bringing the buffer to a list of blocks

(defvar-local rillbuf--blocks nil
  "The blocks shown in the buffer, in order: records (KEY MARKER . TEXT).")

(defvar-local rillbuf--block-table nil
  "Hash table from block key to its record in `rillbuf--blocks'.")

(defun rillbuf--anchor (pos)
  "POS as (KEY . OFFSET) in the block holding it, or (nil . POS)."
  (let* ((key (and (< pos (point-max)) (get-text-property pos 'rillbuf-block)))
         (record (and key rillbuf--block-table (gethash key rillbuf--block-table))))
    (if record
        (cons key (- pos (cadr record)))
      (cons nil pos))))

(defun rillbuf--resolve (anchor)
  "The position of ANCHOR from `rillbuf--anchor' after the buffer changed."
  (let ((record (and (car anchor) (gethash (car anchor) rillbuf--block-table))))
    (if record
        (let* ((start (marker-position (cadr record)))
               (end (+ start (length (cddr record)))))
          (min (+ start (cdr anchor)) (max start (1- end))))
      (min (cdr anchor) (point-max)))))

(defun rillbuf--save-anchors ()
  "Point and the start and point of each window showing the buffer, as anchors."
  (cons (rillbuf--anchor (point))
        (mapcar (lambda (w) (list w (rillbuf--anchor (window-start w))
                                  (rillbuf--anchor (window-point w))))
                (get-buffer-window-list nil nil t))))

(defun rillbuf--restore-anchors (saved)
  "Put point and windows back where SAVED from `rillbuf--save-anchors' says."
  (goto-char (rillbuf--resolve (car saved)))
  (pcase-dolist (`(,w ,start ,pt) (cdr saved))
    (when (window-live-p w)
      (set-window-start w (rillbuf--resolve start) t)
      (set-window-point w (rillbuf--resolve pt)))))

(defun rillbuf--unique-blocks (blocks)
  "BLOCKS with empty ones dropped and repeated keys made unique."
  (let ((seen (make-hash-table :test #'equal))
        out)
    (dolist (b blocks)
      (unless (string-empty-p (cdr b))
        (let ((key (car b)) (n 1))
          (while (gethash key seen)
            (setq n (1+ n) key (format "%s~%d" (car b) n)))
          (puthash key t seen)
          (push (if (eq key (car b)) b
                  (let ((text (copy-sequence (cdr b))))
                    (put-text-property 0 (length text) 'rillbuf-block key text)
                    (cons key text)))
                out))))
    (nreverse out)))

(defun rillbuf--delete-record (record next-start)
  "Delete RECORD's text, which ends at NEXT-START."
  (delete-region (cadr record) next-start)
  (set-marker (cadr record) nil))

(defun rillbuf-render-blocks (blocks)
  "Bring the buffer to BLOCKS, a list of (KEY . TEXT), rewriting what changed.
Blocks whose text is unchanged are left alone.  Point and window starts stay in
the same block, at the same offset."
  (let ((inhibit-read-only t)
        (blocks (rillbuf--unique-blocks blocks))
        (saved (rillbuf--save-anchors))
        (wanted (make-hash-table :test #'equal)))
    (dolist (b blocks) (puthash (car b) t wanted))
    (with-silent-modifications
      ;; 1. Blocks that are gone.
      (let ((tail rillbuf--blocks) kept)
        (while tail
          (let ((record (car tail)))
            (if (gethash (car record) wanted)
                (push record kept)
              (rillbuf--delete-record record (if (cdr tail) (cadr (cadr tail)) (point-max)))))
          (setq tail (cdr tail)))
        (setq rillbuf--blocks (nreverse kept)))
      ;; 2. Walk the new blocks against the old ones.  The buffer always holds
      ;;    the records
      ;; in DONE (reversed) followed by those in CURSOR.
      (let ((cursor rillbuf--blocks)
            (pending (make-hash-table :test #'equal))
            done)
        (dolist (record cursor) (puthash (car record) record pending))
        (dolist (b blocks)
          (let ((key (car b)) (text (cdr b)))
            ;; An old block that moved: the blocks before it in CURSOR come
            ;; out, and come back when their turn arrives.
            (when (and cursor (not (equal (caar cursor) key)) (gethash key pending))
              (while (not (equal (caar cursor) key))
                (remhash (caar cursor) pending)
                (rillbuf--delete-record (car cursor) (if (cdr cursor) (cadr (cadr cursor))
                                                       (point-max)))
                (setq cursor (cdr cursor))))
            (if (and cursor (equal (caar cursor) key))
                (let ((record (car cursor)))
                  (remhash key pending)
                  (unless (equal-including-properties (cddr record) text)
                    (let ((start (marker-position (cadr record)))
                          (end (if (cdr cursor) (cadr (cadr cursor)) (point-max))))
                      (goto-char start)
                      (delete-region start end)
                      ;; Text inserted before the next block's marker must push
                      ;; it along.
                      (insert-before-markers text)
                      (set-marker (cadr record) start)
                      (setcdr (cdr record) text)))
                  (push record done)
                  (setq cursor (cdr cursor)))
              (let ((pos (if cursor (marker-position (cadr (car cursor))) (point-max))))
                (goto-char pos)
                (insert-before-markers text)
                (push (cons key (cons (copy-marker pos) text)) done)))))
        (let ((tail cursor))
          (while tail
            (rillbuf--delete-record (car tail) (if (cdr tail) (cadr (cadr tail)) (point-max)))
            (setq tail (cdr tail))))
        (setq rillbuf--blocks (nreverse done))))
    (setq rillbuf--block-table (make-hash-table :test #'equal :size (length rillbuf--blocks)))
    (dolist (record rillbuf--blocks) (puthash (car record) record rillbuf--block-table))
    (rillbuf--restore-anchors saved)))

(defun rillbuf-clear-blocks ()
  "Empty the buffer and forget its blocks."
  (let ((inhibit-read-only t))
    (dolist (record rillbuf--blocks) (set-marker (cadr record) nil))
    (setq rillbuf--blocks nil
          rillbuf--block-table (make-hash-table :test #'equal))
    (with-silent-modifications (erase-buffer))))

(defun rillbuf-check-blocks ()
  "Signal an error unless the buffer holds exactly its recorded blocks.
For tests."
  (let ((pos (point-min)))
    (dolist (record rillbuf--blocks)
      (unless (= pos (cadr record))
        (error "Block %s starts at %d, expected %d" (car record) (cadr record) pos))
      (let ((text (cddr record)))
        (unless (equal-including-properties (buffer-substring pos (+ pos (length text))) text)
          (error "Block %s text differs from the buffer" (car record)))
        (setq pos (+ pos (length text)))))
    (unless (= pos (point-max))
      (error "Text after the last block: %d to %d" pos (point-max)))))

(provide 'rillbuf-render)
;;; rillbuf-render.el ends here
