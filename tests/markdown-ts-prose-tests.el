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

(ert-deftest prose-sticky-lines-follow-outer-headings ()
  (prose-test-with "# Main\n\n## Sub\n\n### Detail\n\ntext\n"
    (goto-char 1)
    (search-forward "text")
    (should (equal (my/sticky-lines--scopes (point)) '(1 9)))))

;;; markdown-ts-prose-tests.el ends here
