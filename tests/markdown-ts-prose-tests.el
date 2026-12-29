;;; markdown-ts-prose-tests.el --- Markdown configuration integration -*- lexical-binding: t; -*-

(require 'treesit)
(add-to-list 'treesit-extra-load-path
             (expand-file-name "../tree-sitter" (file-name-directory load-file-name)))
(load (expand-file-name "../lisp/markdown-ts-prose/test/markdown-ts-prose-tests.el"
                        (file-name-directory load-file-name)) nil t)
(require 'init-markdown)
(require 'init-sticky-lines)

(ert-deftest prose-configuration-enables-document-bindings ()
  (skip-unless (and (treesit-ready-p 'markdown t)
                    (treesit-ready-p 'markdown-inline t)))
  (with-temp-buffer
    (rename-buffer "prose-test.md" t)
    (insert "# Title")
    (markdown-ts-mode)
    (should markdown-ts-prose-mode)
    (should (eq (key-binding (kbd "C-c C-l")) #'markdown-ts-prose-edit-link))
    (markdown-ts-prose-mode -1)
    (should (eq (key-binding (kbd "C-c C-x m")) #'markdown-ts-prose-mode))))

(ert-deftest prose-diff-layout-is-temporary ()
  (skip-unless (and (treesit-ready-p 'markdown t)
                    (treesit-ready-p 'markdown-inline t)))
  (require 'git-islands-diff)
  (with-temp-buffer
    (rename-buffer "prose-diff-test.md" t)
    (insert "# Title\n")
    (markdown-ts-mode)
    (should markdown-ts-prose-mode)
    (git-islands-diff-mode 1)
    (should-not markdown-ts-prose-mode)
    (git-islands-diff-mode -1)
    (should markdown-ts-prose-mode)
    (markdown-ts-prose-mode -1)
    (git-islands-diff-mode 1)
    (git-islands-diff-mode -1)
    (should-not markdown-ts-prose-mode))
  (let ((snapshot (git-islands-diff-blob-buffer "HEAD" default-directory "test.md" "# Title\n")))
    (unwind-protect
        (should-not (buffer-local-value 'markdown-ts-prose-mode snapshot))
      (kill-buffer snapshot))))

(ert-deftest prose-sticky-lines-follow-outer-headings ()
  (prose-test-with "# Main\n\n## Sub\n\n### Detail\n\ntext\n"
    (goto-char 1)
    (search-forward "text")
    (should (equal (my/sticky-lines--scopes (point)) '(1 9)))))

(ert-deftest prose-pixel-scroll-keeps-point-after-hidden-markup ()
  (prose-test-with "Example `code` here\n"
    (goto-char (point-min))
    (search-forward "`")
    (should (invisible-p (1- (point))))
    (should-not (invisible-p (point)))
    (let ((this-command 'pixel-scroll-precision)
          (disable-point-adjustment nil))
      (run-hooks 'post-command-hook)
      (should disable-point-adjustment)
      (setq disable-point-adjustment nil)
      (forward-char)
      (run-hooks 'post-command-hook)
      (should-not disable-point-adjustment)
      (backward-char)
      (setq this-command 'backward-char)
      (run-hooks 'post-command-hook)
      (should-not disable-point-adjustment))
    (markdown-ts-prose-mode -1)
    (should-not (memq #'my/markdown-keep-scroll-point post-command-hook))))

;;; markdown-ts-prose-tests.el ends here
