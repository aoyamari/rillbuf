;;; rillbuf-forms.el --- Forms: fields edited the Emacs way  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Form, FormControl, Label, Input, TextArea, Select, CheckBoxGroup, RadioGroup
;; and SwitchGroup, with their items.
;;
;; A field is drawn with its current value, which the bridge reads from the
;; runtime's state, and is a button: RET (or mouse-1) edits it the Emacs way.
;; An Input reads a line in the minibuffer, with history.  A Select offers its
;; options with completion, and a TextArea opens a buffer of its own, where
;; C-c C-c sets the text.  A check box, radio button or switch flips at once.
;; The new value goes to the runtime as an `input' message, and the frame that
;; comes back redraws the field, so Emacs never keeps form state of its own.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'wid-edit)
(require 'rillbuf-render)
(require 'rillbuf-buttons)

(declare-function rillbuf-redraw "rillbuf")

(defface rillbuf-field '((t :inherit widget-field))
  "Form fields: the box a value is typed into."
  :group 'rillbuf-faces)

(defface rillbuf-placeholder '((t :inherit (shadow italic)))
  "A field's placeholder, shown while it is empty."
  :group 'rillbuf-faces)

(defface rillbuf-label '((t :inherit bold))
  "Field labels."
  :group 'rillbuf-faces)

(defface rillbuf-field-error '((t :inherit error))
  "What is wrong with a field's value."
  :group 'rillbuf-faces)

(defface rillbuf-checked '((t :inherit success))
  "A check box, radio button or switch that is on."
  :group 'rillbuf-faces)

(defcustom rillbuf-field-width 48
  "Widest an Input, Select or TextArea is drawn, in columns."
  :type 'integer
  :group 'rillbuf)

(defvar rillbuf-field-history nil
  "Values typed into rillbuf form fields.")

(defvar rillbuf--field-label nil
  "The label of the FormControl whose input is being drawn.")

;;;; Values

(defun rillbuf-field-value (node)
  "The current value of field NODE, as the runtime holds it."
  (alist-get 'value (rillbuf-node-field node)))

(defun rillbuf--field-name (node)
  "What to call field NODE in a prompt: its label, placeholder or name."
  (or rillbuf--field-label
      (let ((p (rillbuf-prop node 'placeholder)))
        (and (stringp p) (not (string-empty-p p)) p))
      (rillbuf-text (rillbuf-prop node 'name))))

(defun rillbuf--required-p (node)
  "Non-nil when field NODE's rules require a value."
  (let ((rules (rillbuf-prop node 'rules)))
    (and (consp rules) (eq (alist-get 'required rules) t))))

(defun rillbuf--items (node)
  "The item nodes of NODE's items prop."
  (seq-filter #'rillbuf-node-p (rillbuf-children (rillbuf-prop node 'items))))

(defun rillbuf--flags (node)
  "A CheckBoxGroup's or SwitchGroup's value: an alist of item name to t or nil.
Items without a value yet take their defaultChecked."
  (let ((value (rillbuf-field-value node)))
    (mapcar (lambda (item)
              (let* ((name (rillbuf-text (rillbuf-prop item 'name)))
                     (cell (and (consp value) (assoc name value
                                                     (lambda (k n) (equal (format "%s" k) n))))))
                (cons name (if cell (eq (cdr cell) t)
                             (eq (rillbuf-prop item 'defaultChecked) t)))))
            (rillbuf--items node))))

(defun rillbuf--flags-json (flags)
  "FLAGS from `rillbuf--flags' as a JSON object of booleans."
  (mapcar (lambda (cell) (cons (intern (car cell)) (if (cdr cell) t :false))) flags))

;;;; Editing

(defun rillbuf--set-field (key value)
  "Set the field of node KEY to VALUE in the runtime.
From now on the field shows what is wrong with its value, if anything."
  (unless (rillbuf-touched-p key)
    (rillbuf-touch key)
    (rillbuf-redraw))
  (funcall rillbuf-input-function key value))

(defun rillbuf--edit-field (button)
  "Edit the field behind BUTTON, the way its kind of field is edited."
  (let* ((data (button-get button 'rillbuf-data))
         (key (button-get button 'rillbuf-key))
         (label (plist-get data :label))
         (value (plist-get data :value)))
    (pcase (plist-get data :kind)
      ('input
       (rillbuf--set-field
        key (if (equal (plist-get data :type) "password")
                (read-passwd (format "%s: " label))
              (read-string (format "%s: " label) value 'rillbuf-field-history))))
      ('select
       (let* ((options (plist-get data :options))
              (current (car (rassoc value options)))
              (choice (completing-read (format-prompt label current)
                                       (mapcar #'car options) nil t nil nil current)))
         (rillbuf--set-field key (cdr (assoc choice options)))))
      ('textarea (rillbuf-edit-text key label value))
      ('radio (rillbuf--set-field key (plist-get data :item)))
      ('flag
       (let ((flags (copy-tree (plist-get data :flags)))
             (item (plist-get data :item)))
         (setcdr (assoc item flags) (not (cdr (assoc item flags))))
         (rillbuf--set-field key (rillbuf--flags-json flags)))))))

(defun rillbuf--field-button (text key ctx data)
  "TEXT as a button editing field KEY in CTX; DATA describes the field."
  (rillbuf-button text key
                  :face (plist-get data :face)
                  :action #'rillbuf--edit-field
                  :data data
                  :disabled (rillbuf-ctx-streaming ctx)
                  :help (format "RET: set %s" (plist-get data :label))))

;;;; Text editing buffers, for TextArea

(defvar-local rillbuf--edit-target nil
  "Where the text being edited goes: (ANSWER-BUFFER . KEY).")

(defvar rillbuf-edit-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'rillbuf-edit-finish)
    (define-key map (kbd "C-c C-k") #'rillbuf-edit-abort)
    map)
  "Keymap of `rillbuf-edit-mode'.")

(define-minor-mode rillbuf-edit-mode
  "Minor mode for the text of a rillbuf TextArea.
\\<rillbuf-edit-mode-map>\\[rillbuf-edit-finish] sets the field to this text, \
\\[rillbuf-edit-abort] leaves it as it was."
  :lighter " rillbuf-edit")

(defun rillbuf-edit-text (key label value)
  "Edit VALUE, the text of field KEY called LABEL, in a buffer of its own."
  (let ((answer (current-buffer))
        (buffer (generate-new-buffer (format "*rillbuf-edit: %s*" label))))
    (with-current-buffer buffer
      (text-mode)
      (insert (or value ""))
      (goto-char (point-min))
      (rillbuf-edit-mode 1)
      (setq rillbuf--edit-target (cons answer key))
      (setq header-line-format
            (substitute-command-keys
             (format "Editing %s.  \\<rillbuf-edit-mode-map>\\[rillbuf-edit-finish]: set, \\[rillbuf-edit-abort]: cancel"
                     label))))
    (pop-to-buffer buffer)))

(defun rillbuf-edit-finish ()
  "Set the field to this buffer's text and go back to the answer."
  (interactive)
  (let ((target rillbuf--edit-target)
        (text (buffer-substring-no-properties (point-min) (point-max))))
    (quit-window t)
    (when (buffer-live-p (car target))
      (with-current-buffer (car target)
        (rillbuf--set-field (cdr target) text)))))

(defun rillbuf-edit-abort ()
  "Leave the field as it was and go back to the answer."
  (interactive)
  (quit-window t))

;;;; Drawing

(defun rillbuf--field-block (node lines ctx)
  "The block of field NODE holding LINES in CTX, with the field's error under them.
The error (lang-core's message for a value that breaks the rules) shows once
the reader has set the field or tried to send its form."
  (let* ((key (rillbuf-node-key node))
         (error (alist-get 'error (rillbuf-node-field node))))
    (rillbuf-block key
                   (append lines
                           (when (and error (rillbuf-touched-p key))
                             (rillbuf-wrap (propertize (concat "⚠ " (rillbuf-text error))
                                                       'face 'rillbuf-field-error)
                                           (rillbuf-ctx-width ctx))))
                   ctx)))

(defun rillbuf--field-width (ctx)
  "Width of a field box in CTX."
  (max 8 (min rillbuf-field-width (rillbuf-ctx-width ctx))))

(defun rillbuf--box-text (shown width placeholder)
  "SHOWN (or PLACEHOLDER when SHOWN is empty) in a field box WIDTH wide."
  (let* ((inner (- width 2))
         (text (if (string-empty-p shown)
                   (propertize (or placeholder "") 'face 'rillbuf-placeholder)
                 shown)))
    (concat "[" (rillbuf-pad (rillbuf-truncate text inner) inner) "]")))

(rillbuf-define-component "Input" (node ctx)
  "A one-line field: RET reads its value in the minibuffer, with history.
A password is shown as dots and read without echo."
  (let* ((value (rillbuf-text (rillbuf-field-value node)))
         (type (rillbuf-prop node 'type))
         (shown (if (equal type "password") (make-string (length value) ?•) value))
         (label (rillbuf--field-name node))
         (text (rillbuf--box-text shown (rillbuf--field-width ctx)
                                  (rillbuf-text (rillbuf-prop node 'placeholder)))))
    (list (rillbuf--field-block
           node
           (list (rillbuf--field-button
                  text (rillbuf-node-key node) ctx
                  (list :kind 'input :label label :value value :type type
                        :face 'rillbuf-field)))
           ctx))))

(rillbuf-define-component "TextArea" (node ctx)
  "A box of several lines: RET edits the text in a buffer of its own."
  (let* ((width (rillbuf--field-width ctx))
         (value (rillbuf-text (rillbuf-field-value node)))
         (rows (let ((r (rillbuf-prop node 'rows))) (if (and (integerp r) (> r 0)) (min r 12) 3)))
         (body (if (string-empty-p value)
                   (list (propertize (rillbuf-text (rillbuf-prop node 'placeholder))
                                     'face 'rillbuf-placeholder))
                 (rillbuf-wrap value (- width 4))))
         (lines (append body (make-list (max 0 (- rows (length body))) "")))
         (data (list :kind 'textarea :label (rillbuf--field-name node) :value value
                     :face 'rillbuf-field))
         (key (rillbuf-node-key node)))
    (list (rillbuf--field-block
           node
           (mapcar (lambda (line)
                     (rillbuf--field-button
                      (concat "[ " (rillbuf-pad (rillbuf-truncate line (- width 4)) (- width 4)) " ]")
                      key ctx data))
                   lines)
           ctx))))

(rillbuf-define-component "Select" (node ctx)
  "A choice among options: RET offers them with completion."
  (let* ((items (rillbuf--items node))
         (options (mapcar (lambda (item)
                            (cons (rillbuf-text (or (rillbuf-prop item 'label)
                                                    (rillbuf-prop item 'value)))
                                  (rillbuf-text (rillbuf-prop item 'value))))
                          items))
         (value (rillbuf-field-value node))
         (current (car (rassoc (rillbuf-text value) options)))
         (width (rillbuf--field-width ctx))
         (shown (concat (rillbuf--box-text (or current "") (- width 2)
                                           (or (let ((p (rillbuf-prop node 'placeholder)))
                                                 (and (stringp p) p))
                                               "Choose…"))
                        " ▾")))
    (list (rillbuf--field-block
           node
           (list (rillbuf--field-button
                  shown (rillbuf-node-key node) ctx
                  (list :kind 'select :label (rillbuf--field-name node)
                        :value (and value (rillbuf-text value)) :options options
                        :face 'rillbuf-field)))
           ctx))))

(rillbuf-define-component "SelectItem" (node ctx)
  "An option of a Select, drawn on its own as its label."
  (list (rillbuf-block (rillbuf-node-key node)
                       (list (concat "• " (rillbuf-text (or (rillbuf-prop node 'label)
                                                            (rillbuf-prop node 'value)))))
                       ctx)))

(defun rillbuf--choice-lines (node ctx marks)
  "Lines for the items of choice field NODE in CTX.
MARKS is a function of an item returning (MARK ON DATA): the mark drawn before
the item's label, whether it is on, and the data of its button."
  (let ((width (rillbuf-ctx-width ctx)))
    (mapcan (lambda (item)
              (pcase-let* ((`(,mark ,on ,data) (funcall marks item))
                           (label (rillbuf-text (rillbuf-prop item 'label)))
                           (desc (rillbuf-text (rillbuf-prop item 'description)))
                           ;; An item without a label is named by its description.
                           (`(,label ,desc) (if (string-empty-p label) (list desc "")
                                              (list label desc)))
                           (button (rillbuf--field-button
                                    (concat (propertize mark 'face (if on 'rillbuf-checked
                                                                     'rillbuf-button))
                                            " " label)
                                    (rillbuf-node-key node) ctx data)))
                (cons button
                      (unless (string-empty-p desc)
                        (mapcar (lambda (l) (concat "    " (propertize l 'face 'rillbuf-subtle)))
                                (rillbuf-wrap desc (- width 4)))))))
            (rillbuf--items node))))

(defun rillbuf--flag-component (node ctx on-mark off-mark)
  "Blocks of CheckBoxGroup or SwitchGroup NODE in CTX, with ON-MARK and OFF-MARK."
  (let* ((flags (rillbuf--flags node))
         (label (rillbuf--field-name node)))
    (list (rillbuf--field-block
           node
           (rillbuf--choice-lines
            node ctx
            (lambda (item)
              (let* ((name (rillbuf-text (rillbuf-prop item 'name)))
                     (on (cdr (assoc name flags))))
                (list (if on on-mark off-mark) on
                      (list :kind 'flag :label label :item name :flags flags :face 'default)))))
           ctx))))

(rillbuf-define-component "CheckBoxGroup" (node ctx)
  "Check boxes, one per line: RET on one flips it."
  (rillbuf--flag-component node ctx "[x]" "[ ]"))

(rillbuf-define-component "SwitchGroup" (node ctx)
  "Switches, one per line: RET on one turns it on or off."
  (rillbuf--flag-component node ctx "[on ]" "[off]"))

(rillbuf-define-component "RadioGroup" (node ctx)
  "Radio buttons, one per line: RET on one picks it."
  (let* ((value (rillbuf-field-value node))
         (current (rillbuf-text (or value (rillbuf-prop node 'defaultValue))))
         (label (rillbuf--field-name node)))
    (list (rillbuf--field-block
           node
           (rillbuf--choice-lines
            node ctx
            (lambda (item)
              (let* ((v (rillbuf-text (rillbuf-prop item 'value)))
                     (on (equal v current)))
                (list (if on "(•)" "( )") on
                      (list :kind 'radio :label label :item v :face 'default)))))
           ctx))))

(defun rillbuf--item-component (node ctx mark)
  "An item of a choice field drawn on its own, after MARK, in CTX."
  (let ((label (rillbuf-text (rillbuf-prop node 'label))))
    (list (rillbuf-block (rillbuf-node-key node)
                         (list (concat mark " " (if (string-empty-p label)
                                                    (rillbuf-text (rillbuf-prop node 'description))
                                                  label)))
                         ctx))))

(rillbuf-define-component "CheckBoxItem" (node ctx)
  "A check box of a CheckBoxGroup, drawn on its own."
  (rillbuf--item-component node ctx (if (eq (rillbuf-prop node 'defaultChecked) t) "[x]" "[ ]")))

(rillbuf-define-component "SwitchItem" (node ctx)
  "A switch of a SwitchGroup, drawn on its own."
  (rillbuf--item-component node ctx (if (eq (rillbuf-prop node 'defaultChecked) t) "[on ]" "[off]")))

(rillbuf-define-component "RadioItem" (node ctx)
  "A radio button of a RadioGroup, drawn on its own."
  (rillbuf--item-component node ctx "( )"))

(rillbuf-define-component "Label" (node ctx)
  "A field label, in bold."
  (list (rillbuf-block (rillbuf-node-key node)
                       (rillbuf-wrap (propertize (rillbuf-text (rillbuf-prop node 'text))
                                                 'face 'rillbuf-label)
                                     (rillbuf-ctx-width ctx))
                       ctx)))

(rillbuf-define-component "FormControl" (node ctx)
  "A labelled field: the label in bold (* when required), the field, a hint."
  (let* ((key (rillbuf-node-key node))
         (label (rillbuf-text (rillbuf-prop node 'label)))
         (input (rillbuf-prop node 'input))
         (hint (rillbuf-text (rillbuf-prop node 'hint)))
         (width (rillbuf-ctx-width ctx)))
    (append
     (list (rillbuf-block (concat key "#label")
                          (rillbuf-wrap (concat (propertize label 'face 'rillbuf-label)
                                                (if (and (rillbuf-node-p input)
                                                         (rillbuf--required-p input))
                                                    (propertize " *" 'face 'rillbuf-diagnostic)
                                                  ""))
                                        width)
                          ctx))
     (let ((rillbuf--field-label (if (string-empty-p label) nil label)))
       (rillbuf-render-value input ctx (concat key "/input")))
     (unless (string-empty-p hint)
       (list (rillbuf-block (concat key "#hint")
                            (rillbuf-wrap (propertize hint 'face 'rillbuf-subtle) width)
                            ctx))))))

(rillbuf-define-component "Form" (node ctx)
  "Fields one under the other with a blank line between, then the buttons.
Buttons in a form send its field values along with their action."
  (let* ((key (rillbuf-node-key node))
         (i 0)
         (parts (delq nil
                      (append
                       (mapcar (lambda (child)
                                 (setq i (1+ i))
                                 (rillbuf-render-value child ctx (format "%s/%d" key i)))
                               ;; rillbuf.json: fields and buttons; other libraries: children.
                               (append (rillbuf-children (rillbuf-prop node 'fields))
                                       (rillbuf-children (rillbuf-prop node 'children))))
                       (let ((buttons (rillbuf-prop node 'buttons)))
                         (when buttons
                           (list (rillbuf-render-value buttons ctx (concat key "/buttons")))))))))
    (setq i 0)
    (apply #'append
           (car parts)
           (mapcar (lambda (blocks)
                     (setq i (1+ i))
                     (cons (rillbuf-block (format "%s#gap%d" key i) nil ctx) blocks))
                   (cdr parts)))))

(provide 'rillbuf-forms)
;;; rillbuf-forms.el ends here
