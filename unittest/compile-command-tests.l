;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for compile command resolution (lisp/project.l, issue #449).
;;;
;;; どの言語モードも *compile-command* を立てておらず、build が全部
;;; "make" に倒れていた問題の回帰テスト。プロジェクトマーカ
;;; (Cargo.toml / pom.xml / package.json / pyproject.toml / Makefile)
;;; からの検出と、検出できない場合のモードごとの単一ファイル向け
;;; フォールバックを検証する。
;;;

(require "project")

(use-package "editor")

;;; ---------------------------------------------------------------
;;; フィクスチャ
;;;
;;; unittest/data/compile-command-fixture/
;;;   .project                  プロジェクトルートマーカ。これより上に
;;;                             遡らせないためのストッパ (リポジトリの
;;;                             状態に結果が左右されないようにする)。
;;;   rust-proj/Cargo.toml, src/main.rs
;;;   java-proj/pom.xml, src/Main.java
;;;   ts-proj/package.json, src/index.ts
;;;   py-proj/pyproject.toml, hello.py
;;;   make-proj/Makefile, main.c
;;;   both-proj/Makefile, package.json, index.ts   (Makefile が勝つ)
;;;   plain/hello.py, main.rs, Main.java, index.ts, index.js, sample.l
;;;                             (マーカ無し -> モードのフォールバック)

(defun cc-fixture-root ()
  (concat (si:system-root) "unittest/data/compile-command-fixture/"))

(defun cc-fixture-write (path content)
  (with-open-file (s path :direction :output :if-exists :supersede
		     :if-does-not-exist :create)
    (princ content s)))

(defun cc-fixture-setup ()
  (let ((root (cc-fixture-root)))
    (dolist (d '("" "rust-proj/" "rust-proj/src/" "java-proj/" "java-proj/src/"
		 "ts-proj/" "ts-proj/src/" "py-proj/" "make-proj/" "both-proj/"
		 "plain/"))
      (let ((dir (concat root d)))
	(unless (file-directory-p dir) (create-directory dir))))
    (cc-fixture-write (concat root ".project") "stopper")
    (cc-fixture-write (concat root "rust-proj/Cargo.toml") "[package]\n")
    (cc-fixture-write (concat root "rust-proj/src/main.rs") "fn main() {}\n")
    (cc-fixture-write (concat root "java-proj/pom.xml") "<project/>\n")
    (cc-fixture-write (concat root "java-proj/src/Main.java") "class Main {}\n")
    (cc-fixture-write (concat root "ts-proj/package.json") "{}\n")
    (cc-fixture-write (concat root "ts-proj/src/index.ts") "let x: number;\n")
    (cc-fixture-write (concat root "py-proj/pyproject.toml") "[project]\n")
    (cc-fixture-write (concat root "py-proj/hello.py") "print(1)\n")
    (cc-fixture-write (concat root "make-proj/Makefile") "all:\n")
    (cc-fixture-write (concat root "make-proj/main.c") "int main;\n")
    (cc-fixture-write (concat root "both-proj/Makefile") "all:\n")
    (cc-fixture-write (concat root "both-proj/package.json") "{}\n")
    (cc-fixture-write (concat root "both-proj/index.ts") "let x: number;\n")
    (cc-fixture-write (concat root "plain/hello.py") "print(1)\n")
    (cc-fixture-write (concat root "plain/main.rs") "fn main() {}\n")
    (cc-fixture-write (concat root "plain/Main.java") "class Main {}\n")
    (cc-fixture-write (concat root "plain/index.ts") "let x: number;\n")
    (cc-fixture-write (concat root "plain/index.js") "let x;\n")
    (cc-fixture-write (concat root "plain/sample.l") "(princ 1)\n")
    root))

(defun cc-fixture-teardown ()
  (let ((root (cc-fixture-root)))
    (when (file-directory-p root)
      (dolist (f (directory root :recursive t :file-only t :absolute t))
	(delete-file f :if-does-not-exist :skip))
      (dolist (d (sort (directory root :recursive t :directory-only t :absolute t)
		       #'> :key #'(lambda (p) (length (namestring p)))))
	(delete-directory d :if-does-not-exist :skip))
      (delete-directory root :if-does-not-exist :skip))))

(defmacro with-cc-fixture (&body body)
  `(unwind-protect
       (progn
	 (cc-fixture-setup)
	 ,@body)
     (cc-fixture-teardown)))

;;; バッファにファイルを読み込んでファイル名を持たせ、モードを起動し、
;;; バッファローカルの *compile-command* を返す。
(defun cc-mode-compile-command (path mode)
  (let ((buf (create-new-buffer " *cc-mode-test*")))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (insert-file-contents path)
	  (set-buffer-file-name path)
	  (funcall mode)
	  (and (boundp 'ed::*compile-command*)
	       ed::*compile-command*))
      (ignore-errors
	(set-buffer-modified-p nil buf)
	(delete-buffer buf)))))

;;; ---------------------------------------------------------------
;;; project-detect-build-command

(deftest detect-build-command-cargo ()
  "Cargo.toml があるプロジェクトでは src 配下のファイルからでも cargo build"
  (with-cc-fixture
    (list (project-detect-build-command
	   (concat (cc-fixture-root) "rust-proj/src/main.rs"))
	  (project-detect-build-command
	   (concat (cc-fixture-root) "rust-proj/src/"))))
  => ("cargo build" "cargo build"))

(deftest detect-build-command-pom ()
  "pom.xml -> mvn compile"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "java-proj/src/Main.java")))
  => "mvn compile")

(deftest detect-build-command-package-json ()
  "package.json -> npm run build"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "ts-proj/src/index.ts")))
  => "npm run build")

(deftest detect-build-command-pyproject ()
  "pyproject.toml -> python -m pytest"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "py-proj/hello.py")))
  => "python -m pytest")

(deftest detect-build-command-makefile ()
  "Makefile -> make"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "make-proj/main.c")))
  => "make")

(deftest detect-build-command-makefile-wins ()
  "Makefile と package.json が同居するなら手書きの Makefile を優先する"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "both-proj/index.ts")))
  => "make")

(deftest detect-build-command-none ()
  "マーカが無ければ nil。プロジェクトルート (.project) の外には出ない"
  (with-cc-fixture
    (project-detect-build-command
     (concat (cc-fixture-root) "plain/hello.py")))
  => nil)

;;; ---------------------------------------------------------------
;;; project-default-build-command の優先順位

(deftest default-build-command-uses-detection ()
  "build.l も *compile-command* も無ければマーカ検出に倒れる"
  (with-cc-fixture
    (project-default-build-command (concat (cc-fixture-root) "rust-proj/")))
  => "cargo build")

(deftest default-build-command-user-var-wins ()
  "ユーザーまたはモードが立てた *compile-command* はマーカ検出に優先する"
  (with-cc-fixture
    (let ((*compile-command* "user command"))
      (declare (special *compile-command*))
      (project-default-build-command (concat (cc-fixture-root) "rust-proj/"))))
  => "user command")

(deftest default-build-command-make-is-last-resort ()
  "何も無ければ従来どおり make"
  (with-cc-fixture
    (project-default-build-command (concat (cc-fixture-root) "plain/")))
  => "make")

;;; ---------------------------------------------------------------
;;; モードが立てる *compile-command*

(deftest rust-mode-compile-command-project ()
  "Cargo プロジェクトの rust-mode は cargo build"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "rust-proj/src/main.rs") 'rust-mode))
  => "cargo build")

(deftest rust-mode-compile-command-fallback ()
  "マーカ無しの rust-mode は rustc <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/main.rs") 'rust-mode))
  => "rustc main.rs")

(deftest python-mode-compile-command-project ()
  "pyproject.toml のある python-mode は python -m pytest"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "py-proj/hello.py") 'python-mode))
  => "python -m pytest")

(deftest python-mode-compile-command-fallback ()
  "マーカ無しの python-mode は python -m py_compile <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/hello.py") 'python-mode))
  => "python -m py_compile hello.py")

(deftest java-mode-compile-command-project ()
  "pom.xml のある java-mode は mvn compile"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "java-proj/src/Main.java") 'java-mode))
  => "mvn compile")

(deftest java-mode-compile-command-fallback ()
  "マーカ無しの java-mode は javac <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/Main.java") 'java-mode))
  => "javac Main.java")

(deftest typescript-mode-compile-command-project ()
  "package.json のある typescript-mode は npm run build"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "ts-proj/src/index.ts") 'typescript-mode))
  => "npm run build")

(deftest typescript-mode-compile-command-fallback ()
  "マーカ無しの typescript-mode は tsc --noEmit <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/index.ts") 'typescript-mode))
  => "tsc --noEmit index.ts")

(deftest javascript-mode-compile-command-fallback ()
  "マーカ無しの javascript-mode は node --check <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/index.js") 'javascript-mode))
  => "node --check index.js")

(deftest lisp-mode-compile-command-fallback ()
  "マーカ無しの lisp-mode は xyzzy-batch -q -load <file>"
  (with-cc-fixture
    (cc-mode-compile-command
     (concat (cc-fixture-root) "plain/sample.l") 'lisp-mode))
  => "xyzzy-batch -q -load sample.l")
