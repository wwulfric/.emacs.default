;;; init-markdown.el --- Markdown reading and editing -*- lexical-binding: t; -*-

(defvar markdown-ts-mode-map)
(defvar markdown-ts-prose-mode-map)
(declare-function markdown-ts-prose-edit-link "markdown-ts-prose")

(autoload 'markdown-ts-prose-mode "markdown-ts-prose" nil t)

(defun my/markdown-setup ()
  "Leave hidden documentation popups and embedded code buffers alone."
  (when (and (eq major-mode 'markdown-ts-mode)
             (not (string-prefix-p " " (buffer-name)))
             (not (buffer-base-buffer))
             (treesit-parser-list nil 'markdown))
    (markdown-ts-prose-mode 1)))

(add-hook 'markdown-ts-mode-hook #'my/markdown-setup)

(with-eval-after-load 'markdown-ts-mode
  (keymap-set markdown-ts-mode-map "C-c C-x m" #'markdown-ts-prose-mode))

(with-eval-after-load 'markdown-ts-prose
  (keymap-set markdown-ts-prose-mode-map "C-c C-l" #'markdown-ts-prose-edit-link))

(provide 'init-markdown)
;;; init-markdown.el ends here
