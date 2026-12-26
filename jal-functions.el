;;; jal-functions.el --- Custom Emacs functions -*- lexical-binding: t; -*-

;; Author: JAL
;; Description: Custom functions loaded by Spacemacs user-config

;;; Commentary:
;; Load via (add-to-list 'load-path "~/GNU_files") in user-init
;; and (require 'jal-functions) in user-config

;;; Code:

;;;; Customization

(defgroup jal nil
  "Personal customizations and helper functions."
  :group 'convenience)

;;;; Snippet insertion

(defvar helm-yas-use-prefix)

(defun jal/helm-yas-insert-snippet (complete-prefix)
  "Browse snippets without filtering by the word before point.
With COMPLETE-PREFIX (interactively, C-u), use Helm-YAS prefix completion.
Ordinary insertion leaves preceding text intact and supports region wrapping."
  (interactive "P")
  (require 'helm-c-yasnippet)
  (let ((helm-yas-use-prefix (not (null complete-prefix))))
    (spacemacs/helm-yas)))

;;;; Date insertion

(defun jal/insert-current-date ()
  "Insert the current date in 'Mon DD, YYYY' format."
  (interactive)
  (when (fboundp 'evil-append)
    (evil-append 1))
  (insert (format-time-string "%b %d, %Y")))

;;;; Mermaid support

(defun jal/markdown-compile-mermaid-at-point ()
  "Compile mermaid code block at point in markdown and display the result."
  (interactive)
  (save-excursion
    (when (re-search-backward "```mermaid" nil t)
      (forward-line 1)
      (let ((start (point)))
        (when (re-search-forward "```" nil t)
          (forward-line 0)
          (let ((code (buffer-substring-no-properties start (point)))
                (tmp-file (make-temp-file "mermaid-" nil ".mmd"))
                (out-file (make-temp-file "mermaid-" nil ".png")))
            (with-temp-file tmp-file (insert code))
            (if (zerop (call-process "mmdc" nil nil nil "-i" tmp-file "-o" out-file))
                (find-file out-file)
              (message "Mermaid compilation failed"))))))))

;;;; WSL2 SSH agent fix

(defun jal/setup-ssh-agent ()
  "Ensure SSH_AUTH_SOCK is set, particularly for WSL2."
  (unless (getenv "SSH_AUTH_SOCK")
    ;; Copy only this variable: `exec-path-from-shell-initialize' would start a
    ;; second shell and replace the PATH set up in `dotspacemacs/user-env'.
    (when (fboundp 'exec-path-from-shell-copy-env)
      (exec-path-from-shell-copy-env "SSH_AUTH_SOCK"))))

;;;; Terminal clipboard support

(defun jal/setup-terminal-clipboard ()
  "Enable clipboard integration for terminal Emacs via clipetty.
Only activates in non-graphical frames (e.g., Emacs -nw in tmux)."
  (unless (display-graphic-p)
    (when (require 'clipetty nil t)
      (global-clipetty-mode 1)
      (message "Clipetty enabled for terminal clipboard integration"))))

;;;; Evil escape helpers

(defun jal/inhibit-evil-escape-unless-typing ()
  "Return non-nil when `j' moves the cursor instead of typing a letter.

`evil-escape' waits up to `evil-escape-delay' after each `j', to see whether
`k' follows.  That is only useful while typing: in visual state, after an
operator, or in Dired, Magit and help buffers it delays the movement, and a
quick `j' `k' could close the buffer."
  (not (or (memq evil-state '(insert replace hybrid iedit-insert))
           (window-minibuffer-p)
           (bound-and-true-p isearch-mode))))

;;;; Context-aware quit

(defun jal/keyboard-quit-dwim ()
  "Do-What-I-Mean quit, suitable for binding to <escape> globally.

Unlike a bare `keyboard-quit', this dismisses whatever is actually
active:

- with an active region, cancel it;
- with a completion list open, close its window;
- inside the minibuffer (at any recursion depth), abort it -- even when
  point is in another window;
- otherwise fall back to `keyboard-quit'.

Works in GUI and terminal Emacs.  Evil binds <escape> in its own state
maps at higher priority, so this only takes effect where Evil does not
already handle it (minibuffer, completion, Emacs-state / special buffers)."
  (interactive)
  (cond
   ((region-active-p)
    (keyboard-quit))
   ((derived-mode-p 'completion-list-mode)
    (delete-completion-window))
   ((> (minibuffer-depth) 0)
    (abort-recursive-edit))
   (t
    (keyboard-quit))))

;;;; LaTeX navigation

;; Section motions match only sectioning commands. The regexp is derived from
;; AUCTeX's buffer-local `LaTeX-section-list' (part/chapter/section/subsection
;; ... plus any the document class adds), so it tracks what AUCTeX considers a
;; section -- unlike `outline-regexp', which also matches \documentclass,
;; environment \begin lines, etc. Defined as evil motions so they honor a
;; numeric count, work in operator/visual state, and push the prior point onto
;; the jump list.

(defun jal//latex-section-regexp ()
  "Return a regexp matching any sectioning command known to AUCTeX.
Anchored at line start so it lands on the heading, not on an inline
cross-reference to it."
  (concat "^[ \t]*" (regexp-quote TeX-esc)
          "\\(?:"
          (mapconcat (lambda (entry) (regexp-quote (car entry)))
                     LaTeX-section-list "\\|")
          "\\)\\*?"))

(evil-define-motion jal/latex-next-section (count)
  "Move to the next LaTeX section heading.
With COUNT, move that many headings forward."
  :jump t
  (let ((re (jal//latex-section-regexp))
        (case-fold-search nil))
    (dotimes (_ (or count 1))
      (end-of-line)                       ; step off the current heading line
      (if (re-search-forward re nil t)
          (goto-char (match-beginning 0))
        (goto-char (point-max))))))

(evil-define-motion jal/latex-previous-section (count)
  "Move to the previous LaTeX section heading.
With COUNT, move that many headings backward."
  :jump t
  (let ((re (jal//latex-section-regexp))
        (case-fold-search nil))
    (dotimes (_ (or count 1))
      (beginning-of-line)                 ; step off the current heading line
      (if (re-search-backward re nil t)
          (goto-char (match-beginning 0))
        (goto-char (point-min))))))

;;;; LaTeX / LSP performance helpers

(defvar company-backends)
(defvar lsp-completion-mode)

(defun jal/lsp-origami-skip-latex-p (&rest _args)
  "Return nil in LaTeX buffers so `lsp-origami' does not duplicate `TeX-fold-mode'."
  (not (derived-mode-p 'latex-mode)))

(defun jal/lsp-dedup-company-capf ()
  "Drop bare `company-capf' when a grouped `(company-capf ...)' backend exists.
`lsp-completion-mode' prepends bare `company-capf' via `cl-adjoin' with
`equal', shadowing Spacemacs's `(company-capf :with company-yasnippet)'."
  (when (and (bound-and-true-p lsp-completion-mode)
             (boundp 'company-backends)
             (memq 'company-capf company-backends)
             (seq-some (lambda (backend)
                         (and (listp backend) (memq 'company-capf backend)))
                       company-backends))
    (setq-local company-backends (delq 'company-capf company-backends))))

(defun jal/lsp-latex-filter-space-trigger (res)
  "Ignore space as an LSP completion trigger character in LaTeX buffers.
texlab advertises \" \" as a trigger character, causing spurious idle
`textDocument/completion' round-trips after spaces in prose."
  (unless (and (equal res " ") (derived-mode-p 'latex-mode))
    res))

;;;; Keybindings
;; Direct calls - this file is loaded from user-config after layers init

;; org-mode: SPC m o c - insert date
(spacemacs/set-leader-keys-for-major-mode 'org-mode
  "oc" 'jal/insert-current-date)

;; latex-mode: SPC m o c - insert date
(spacemacs/set-leader-keys-for-major-mode 'latex-mode
  "oc" 'jal/insert-current-date)

;; latex-mode: section navigation (SPC m j ...)
(spacemacs/declare-prefix-for-mode 'latex-mode "mj" "jump")
(spacemacs/set-leader-keys-for-major-mode 'latex-mode
  "jn" 'jal/latex-next-section
  "jp" 'jal/latex-previous-section
  "jj" 'helm-imenu)

;; latex-mode: vim-style section motions. Bind them in evil-tex's map: its own
;; ]] and [[ take precedence over LaTeX-mode-map and ignore a count.
(with-eval-after-load 'evil-tex
  (evil-define-key '(normal motion) evil-tex-mode-map
    "]]" 'jal/latex-next-section
    "[[" 'jal/latex-previous-section))

;; markdown-mode (inherited by gfm-mode): SPC m M - compile mermaid at point
(spacemacs/set-leader-keys-for-major-mode 'markdown-mode
  "M" 'jal/markdown-compile-mermaid-at-point)

(provide 'jal-functions)
;;; jal-functions.el ends here
