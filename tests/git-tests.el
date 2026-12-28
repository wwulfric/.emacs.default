;;; git-tests.el --- Git sidebar colors and fringe previews -*- lexical-binding: t; -*-

;; Run: emacs -Q --batch -l tests/git-tests.el -f ert-run-tests-batch-and-exit
;; The Git tool windows themselves are the git-islands package, tested in
;; its own repository; these test what this configuration builds on it.
(require 'ert)
(require 'cl-lib)

(let ((default-directory (expand-file-name "../lisp/" (file-name-directory
                                                       (or load-file-name buffer-file-name)))))
  (add-to-list 'load-path default-directory)
  (normal-top-level-add-subdirs-to-load-path)
  (add-to-list 'load-path (expand-file-name "ui" default-directory)))

(require 'frame-setting)
(require 'git-islands-test-helpers)
(require 'git-sidebar)
(require 'git-hunk)
(require 'git-hunk-popup)

;;;; Sidebar colors

(ert-deftest my/git-sidebar-index-ranks-folders ()
  (let* ((root "/repo/")
         (entry (lambda (path kind index worktree)
                  (git-islands-entry-create :path path :kind kind :index index :worktree worktree)))
         (status (git-islands-status-create
                  :root root
                  :entries (list (funcall entry "a/new.txt" 'untracked ?. ??)
                                 (funcall entry "a/b/x.el" 'changed ?. ?M)
                                 (funcall entry "c/only-new.txt" 'untracked ?. ??)
                                 (funcall entry "d/added.el" 'changed ?A ?.)
                                 (funcall entry "e/both.el" 'unmerged ?U ?U))))
         (table (my/git-sidebar-index status)))
    (should (eq (gethash "/repo/a/new.txt" table) 'git-islands-untracked))
    (should (eq (gethash "/repo/a/b/x.el" table) 'git-islands-modified))
    (should (eq (gethash "/repo/a" table) 'git-islands-modified))
    (should (eq (gethash "/repo/a/b" table) 'git-islands-modified))
    (should (eq (gethash "/repo/c" table) 'git-islands-untracked))
    (should (eq (gethash "/repo/d/added.el" table) 'git-islands-added))
    (should (eq (gethash "/repo/d" table) 'git-islands-modified))
    (should (eq (gethash "/repo/e" table) 'git-islands-conflict))
    (should-not (gethash "/repo" table))))

(ert-deftest my/git-sidebar-colors-rows ()
  (git-islands-test-with-repo
    (git-islands-test-write "README" "changed\n")
    (git-islands-test-write "fresh.txt" "new\n")
    (let ((sidebar (my/sidebar-buffer root)))
      (git-islands-test-fetch root)
      (with-current-buffer sidebar
        (should (equal my/git-sidebar-root root))
        (cl-flet ((face-of (name)
                    (goto-char (point-min))
                    (search-forward name)
                    (seq-some (lambda (overlay) (overlay-get overlay 'face))
                              (seq-filter (lambda (overlay) (overlay-get overlay 'my/sidebar-label))
                                          (overlays-at (match-beginning 0))))))
          (should (eq (face-of "README") 'git-islands-modified))
          (should (eq (face-of "fresh.txt") 'git-islands-untracked))
          (should-not (face-of "src")))))))

(ert-deftest my/git-sidebar-colors-when-status-came-first ()
  (git-islands-test-with-repo
    (git-islands-test-write "README" "changed\n")
    ;; Another view read the status before the sidebar existed.
    (git-islands-test-fetch root)
    (with-current-buffer (my/sidebar-buffer root)
      (goto-char (point-min))
      (search-forward "README")
      (should (eq (seq-some (lambda (overlay) (overlay-get overlay 'face))
                            (seq-filter (lambda (o) (overlay-get o 'my/sidebar-label))
                                        (overlays-at (match-beginning 0))))
                  'git-islands-modified)))))

;;;; Change previews

(ert-deftest my/git-hunk-narrowed-unsaved-change ()
  (git-islands-test-with-repo
    (git-islands-test-write "README" "Title\n\n## Request\n\nEnd\n")
    (git-islands-test-git "commit" "-qam" "Add headings")
    (with-current-buffer (find-file-noselect "README")
      (search-forward "Request")
      (replace-match "请求关键字段")
      (save-excursion (search-forward "End") (replace-match "Last"))
      (narrow-to-region (line-beginning-position) (point-max))
      (let* ((before (list (point-min) (point) (point-max)))
             (result (diff-hl-show-hunk-buffer)))
        (should (equal before (list (point-min) (point) (point-max))))
        (should (= (cadr result) 2))
        (should (equal diff-hl-show-hunk--original-content "## Request"))
        (with-current-buffer (car result)
          (should (equal (buffer-string) "-## Request\n+## 请求关键字段\n"))))
      ;; The last hunk must stop before "Diff finished".
      (search-forward "Last")
      (with-current-buffer (car (diff-hl-show-hunk-buffer))
        (should (equal (buffer-string) "-End\n+Last\n"))
        (should (equal diff-hl-show-hunk--original-content "End"))))))

(ert-deftest my/git-hunk-popup-preserves-patch-and-styles-wrapped-lines ()
  (with-temp-buffer
    (let ((patch "-removed\n+added\n+\n\\ No newline at end of file\n"))
      (insert patch)
      (diff-mode)
      (read-only-mode 1)
      (goto-char (point-min))
      (forward-line 1)
      (let ((pos (point)))
        ;; Batch frames report one pixel per column.  Use a GUI cell width.
        (cl-letf (((symbol-function 'frame-char-width) (lambda (&optional _) 11)))
          (should (= 54 (my/diff-hl--style 96 42))))
        (should (= (point) pos)))
      (should (equal (buffer-substring-no-properties (point-min) (point-max)) patch))
      (should buffer-read-only)
      (should word-wrap-by-category)
      (should (string-match-p "Line 42.*[+]2.*−1" header-line-format))
      (should (eq (key-binding "r") 'diff-hl-show-hunk-revert-hunk))
      (goto-char (point-min))
      (dolist (face '(diff-removed diff-added diff-added))
        (should (eq (plist-get (get-text-property (point) 'face) :inherit) face))
        (should (equal (get-text-property (point) 'display) ""))
        (should (equal (get-text-property (point) 'line-prefix)
                       (if (eq face 'diff-added) " +  " " −  ")))
        (should (eq (get-text-property 0 'face (get-text-property (point) 'wrap-prefix))
                    face))
        (forward-line 1))
      (should (eq (get-text-property (point) 'face) 'shadow)))))

(ert-deftest my/git-hunk-popup-buttons-act-only-on-release ()
  (let* ((buttons (my/diff-hl--buttons
                   '(("vcs/revert" diff-hl-show-hunk-revert-hunk "Revert"))))
         (map (get-text-property 0 'local-map buttons))
         (calls 0))
    (cl-letf (((symbol-function 'diff-hl-show-hunk-revert-hunk)
               (lambda () (interactive) (cl-incf calls))))
      (dolist (event '([header-line down-mouse-1] [header-line drag-mouse-1]
                       [header-line down-mouse-1]))
        (call-interactively (lookup-key map event))
        (should (zerop calls)))
      (call-interactively (lookup-key map [header-line mouse-1]))
      (should (= calls 1)))))

(ert-deftest my/git-hunk-popup-narrow-header-keeps-close ()
  (let ((header (my/diff-hl--toolbar 1 42 2 1)))
    (should-not (string-match-p "Line 42" header))
    (should (text-property-any 0 (length header) 'pointer 'hand header))
    (should (equal (get-text-property (- (length header) 2) 'help-echo header) "Close (q)"))))

(ert-deftest my/git-hunk-popup-terminal-uses-inline-preview ()
  (cl-letf (((symbol-function 'display-graphic-p) #'ignore)
            ((symbol-function 'diff-hl-show-hunk-inline) #'list))
    (should (equal (my/diff-hl-show-hunk (current-buffer) 3)
                   (list (current-buffer) 3)))))

(ert-deftest my/git-hunk-saved-change-preserves-diff-like-content ()
  (git-islands-test-with-repo
    (git-islands-test-write "README" "-- before\n")
    (git-islands-test-git "commit" "-qam" "Change text")
    (git-islands-test-write "README" "++ after\n")
    (with-current-buffer (find-file-noselect "README")
      (with-current-buffer (car (diff-hl-show-hunk-buffer))
        (should (equal (buffer-string) "--- before\n+++ after\n"))
        (should (equal diff-hl-show-hunk--original-content "-- before"))))))

(ert-deftest my/git-hunk-stale-marker-does-not-preview-file-headers ()
  (git-islands-test-with-repo
    (with-current-buffer (find-file-noselect "README")
      (goto-char (point-max))
      (insert "new\n")
      (goto-char (point-min))
      (let* ((source (current-buffer))
             (hidden nil)
             (diff-hl-show-hunk--hide-function (lambda () (setq hidden t)))
             (diff-hl-show-hunk--original-window (selected-window))
             (diff-hl-show-hunk--original-buffer (window-buffer))
             (diff-hl-show-hunk--original-content "previous")
             (diff-hl-show-hunk--original-overlay (make-overlay 1 2)))
        (should-error (diff-hl-show-hunk-buffer) :type 'user-error)
        (should hidden)
        (should (eq source (current-buffer)))
        (should-not diff-hl-show-hunk--hide-function)
        (should-not diff-hl-show-hunk--original-content)
        (should-not diff-hl-show-hunk--original-overlay)))))

(ert-deftest my/git-hunk-revert-eof-deletion-keeps-earlier-change ()
  (git-islands-test-with-repo
    (git-islands-test-write "README" "one\ntwo\nthree\nfour\n")
    (git-islands-test-git "commit" "-qam" "Add lines")
    (git-islands-test-write "README" "ONE\ntwo\nthree\n")
    (save-window-excursion
      (find-file "README")
      (let ((diff-hl-show-hunk-function #'ignore)
            (diff-hl-update-async nil)
            (diff-hl-show-staged-changes t))
        (diff-hl-mode 1)
        (diff-hl-update)
        (goto-char (point-max))
        (diff-hl-show-hunk)
        (should (equal diff-hl-show-hunk--original-content "four"))
        (diff-hl-show-hunk-revert-hunk)
        (should (equal (buffer-string) "ONE\ntwo\nthree\nfour\n"))))))

(ert-deftest my/git-hunk-matches-deletions-and-multiline-additions ()
  (with-temp-buffer
    (insert "--- /tmp/old\n+++ /tmp/new\n"
            "@@ -1 +0,0 @@\n-removed\n"
            "@@ -4,0 +4,2 @@ heading\n+one\n+two\n\\ No newline at end of file\n"
            "\nDiff finished.\n")
    (should (equal (my/diff-hl--hunk-at-line 1) '("-removed\n" nil)))
    (should-not (my/diff-hl--hunk-at-line 3))
    (should (equal (my/diff-hl--hunk-at-line 5)
                   '("+one\n+two\n\\ No newline at end of file\n" 1)))
    (should-not (my/diff-hl--hunk-at-line 6))))

;;; git-tests.el ends here
