;;; ai-islands-tests.el --- Request lifecycle and staged Git snapshots -*- lexical-binding: t; -*-

(require 'ert)
(require 'ai-islands)
(require 'ai-islands-git)
(require 'git-islands-commit-panel)

(defun ai-islands-test--wait (predicate)
  (let ((end (+ (float-time) 4)))
    (while (and (not (funcall predicate)) (< (float-time) end))
      (accept-process-output nil 0.02))
    (should (funcall predicate))))

(ert-deftest ai-islands-finish-once-even-on-synchronous-and-late-replies ()
  (let* (results stopped deliver
         (ai-islands-task-profiles '((rank . fast)))
         (ai-islands-profiles
          (list (list 'fast :start
                      (lambda (_profile _instruction _input _output finish)
                        (setq deliver finish)
                        (funcall finish '(:status ok :text "[7,3]"))
                        (lambda () (setq stopped t))))))
         (handle (ai-islands-generate :task 'rank :input "test" :output 'json
                                      :on-finish (lambda (r) (push r results)))))
    (should-not results)
    (ai-islands-cancel handle)
    (ai-islands-cancel handle)
    (funcall deliver '(:status ok :text "[99]"))
    (ai-islands-test--wait (lambda () results))
    (should stopped)
    (should (equal results '((:status cancelled))))))

(ert-deftest ai-islands-json-parsing-and-malformed-output ()
  (dolist (case '(("[2,9]" (:status ok :value (2 9)))
                  ("not JSON" error)))
    (let* ((ai-islands-profiles
            (list (list 'default :start
                        (lambda (_p _i _text _type finish)
                          (funcall finish (list :status 'ok :text (car case))) nil))))
           result)
      (ai-islands-generate :task 'rank :input "rank" :output 'json
                           :on-finish (lambda (r) (setq result r)))
      (ai-islands-test--wait (lambda () result))
      (if (eq (cadr case) 'error)
          (should (eq (plist-get result :status) 'error))
        (should (equal result (cadr case)))))))

(defmacro ai-islands-test--with-repo (&rest body)
  (declare (indent 0))
  `(let ((root (file-name-as-directory (make-temp-file "islands-git-" t))))
     (unwind-protect
         (with-temp-buffer
           (let ((default-directory root))
             (ai-islands-git--git "init" "-q")
             (ai-islands-git--git "config" "user.name" "ERT")
             (ai-islands-git--git "config" "user.email" "ert@example.invalid")
             (git-islands-message-mode)
             (setq-local git-islands-message-root root)
             ,@body))
       (delete-directory root t))))

(ert-deftest ai-islands-git-generates-only-staged-lines-in-first-commit ()
  (ai-islands-test--with-repo
    (with-temp-file "sample" (insert "STAGED text\n"))
    (ai-islands-git--git "add" "sample")
    (with-temp-file "sample" (insert "private unstaged edit\n"))
    (let* (sent
           (ai-islands-profiles
            (list (list 'default :start
                        (lambda (_p _i input _type finish)
                          (setq sent input)
                          (funcall finish '(:status ok :text "Add sample")) nil)))))
      (insert "a hint")
      (ai-islands-git-generate)
      (ai-islands-test--wait (lambda () (not ai-islands-git--job)))
      (should (string-match-p "STAGED text" sent))
      (should-not (string-match-p "private unstaged edit" sent))
      (should (string-match-p "a hint" sent))
      (should (equal (buffer-string) "Add sample"))
      (let ((last-command nil)) (undo 1))
      (should (equal (buffer-string) "a hint")))))

(ert-deftest ai-islands-git-preserves-draft-after-typing-or-index-change ()
  (dolist (change '(typing index))
    (ai-islands-test--with-repo
      (with-temp-file "file" (insert "v1"))
      (ai-islands-git--git "add" "file")
      (let* (deliver
             (ai-islands-profiles
              (list (list 'default :start
                          (lambda (_p _i _text _type finish) (setq deliver finish) nil)))))
        (insert "my draft")
        (ai-islands-git-generate)
        (ai-islands-test--wait (lambda () deliver))
        (if (eq change 'index)
            (progn (with-temp-file "file" (insert "v2")) (ai-islands-git--git "add" "file"))
          (insert " continued"))
        (funcall deliver '(:status ok :text "stale proposal"))
        (ai-islands-test--wait (lambda () (not ai-islands-git--job)))
        (should (string-prefix-p "my draft" (buffer-string)))
        (should (equal ai-islands-git--suggestion "stale proposal"))))))

(ert-deftest ai-islands-git-amend-includes-original-commit-without-new-staging ()
  (ai-islands-test--with-repo
    (should-error (ai-islands-git-generate) :type 'user-error)
    (with-temp-file "original" (insert "root commit line"))
    (ai-islands-git--git "add" "original")
    (ai-islands-git--git "commit" "-qm" "Original title")
    (should-error (ai-islands-git-generate) :type 'user-error)
    (git-islands-message-toggle-amend)
    (let* (sent
           (ai-islands-profiles
            (list (list 'default :start
                        (lambda (_p _i input _type finish)
                          (setq sent input)
                          (funcall finish '(:status ok :text "New title")) nil)))))
      (ai-islands-git-generate)
      (ai-islands-test--wait (lambda () (not ai-islands-git--job)))
      (should (string-match-p "Original title" sent))
      (should (string-match-p "root commit line" sent))
      (should (equal (buffer-string) "New title")))))

;;; ai-islands-tests.el ends here
