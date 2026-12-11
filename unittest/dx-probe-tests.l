;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for misc/dx-probe.l — the parts that do not need real Windows.
;;; 実機コンテキスト (windows/wsl) の実行は tools/dx-probe-run.sh の仕事で、
;;; ここで守るのはハーネスロジックそのもの:
;;;   - 言語テーブルとサンプル/フィクスチャの整合
;;;   - フィクスチャのコンパイラ出力が errors.l のパーサで正しい行に着地する
;;;     (php のように着地しないものは、そのことを固定する)

(defparameter *dx-probe-file* "misc/dx-probe.l")

;; DX_PROBE_CTX を立てずに load するので関数定義だけ行われ、probe は走らない。
(load *dx-probe-file*)

(defun dx-test-samples-root ()
  (merge-pathnames "misc/dx-probe/samples" (cwd)))

(defun dx-test-spec (lang)
  (find lang *dx-langs* :key #'car))

(deftest dx-probe-lang-table-covers-ten-languages ()
  "10 言語すべてがテーブルにある"
  (sort (copy-list (mapcar #'car *dx-langs*)) #'string-lessp)
  => (clojure java kotlin lisp php python ruby rust scheme typescript))

(deftest dx-probe-samples-exist ()
  "各言語のサンプルソースが実際に配置されている"
  (mapcar #'(lambda (spec)
	      (file-exist-p
	       (dx-join (dx-test-samples-root)
			(getf (cdr spec) :subdir)
			(getf (cdr spec) :srcfile))))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-probe-samples-have-build-config ()
  "各サンプルに .xyzzy.d/build.l がある (build capability の対象)"
  (mapcar #'(lambda (spec)
	      (file-exist-p
	       (dx-join (dx-test-samples-root)
			(getf (cdr spec) :subdir)
			".xyzzy.d/build.l")))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-probe-fixtures-exist ()
  "fixture を持つと宣言した言語には fixture ファイルがある"
  (mapcar #'(lambda (spec)
	      (let ((f (getf (cdr spec) :fixture)))
		(or (null f)
		    (file-exist-p
		     (dx-join (dx-test-samples-root) ".." "fixtures" f)))))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-fixture-substitutes-file ()
  "@FILE@ がソースの絶対パスに置き換わる"
  (let* ((spec (dx-test-spec 'python))
	 (src (dx-join (dx-test-samples-root) "python" "hello.py"))
	 (text (dx-fixture-text spec src)))
    (and (string-match (dx-file src) text)
	 (not (string-match "@FILE@" text))))
  => t)

;;; ------------------------------------------------------------------
;;; error-jump: フィクスチャをパーサに通した着地点
;;;
;;; 期待値は言語ごとに違う。php の「Parse error: ... in file on line N」は
;;; 現在の *error-regexp-list* では拾えない — それがこの probe で見つけた
;;; 実測なので、拾えないことをテストとして固定する。パーサが php を拾う
;;; ように直されたら、このテストが赤くなって教えてくれる (そのときは
;;; 期待を直す)。

;;; clojure も拾えないが、理由が違う: `(file.clj:6:14)' 形式の regexp は
;;; ファイル名に `:' を許さないので、ドライブレター付きの絶対パス
;;; (Z:/... C:/...) が乗らない。**Windows では clojure のエラージャンプが
;;; 事実上動かない** という実測。UNC パス (wsl コンテキスト) なら colon が
;;; 無いので通るはずで、これはコンテキスト差のある capability の例になる。

(defparameter *dx-error-jump-expectations*
  '((java       . pass)
    (kotlin     . pass)
    (scheme     . pass)
    (clojure    . no-parse) ; Windows パスは colon で regexp に乗らない (下のコメント参照)
    (rust       . pass)
    (typescript . pass)
    (php        . no-parse)   ; "in file on line N" は今のパーサに無い形式
    (ruby       . pass)
    (python     . pass)))

(deftest dx-error-jump-landing ()
  "フィクスチャ出力からの着地が言語ごとの期待と一致する"
  (mapcar
   #'(lambda (cell)
       (let* ((lang (car cell))
	      (spec (dx-test-spec lang))
	      (src (dx-join (dx-test-samples-root)
			    (getf (cdr spec) :subdir)
			    (getf (cdr spec) :srcfile)))
	      (text (dx-fixture-text spec src))
	      (landing (and text (dx-parse-error-text text))))
	 (cons lang
	       (cond ((null landing) 'no-parse)
		     ((eql (cadr landing) (getf (cdr spec) :expect-line)) 'pass)
		     (t 'wrong-line)))))
   *dx-error-jump-expectations*)
  => ((java . pass)
      (kotlin . pass)
      (scheme . pass)
      (clojure . no-parse)
      (rust . pass)
      (typescript . pass)
      (php . no-parse)
      (ruby . pass)
      (python . pass)))

;;; ------------------------------------------------------------------
;;; 小道具の単体

(deftest dx-join-uses-forward-slashes ()
  (dx-join "a/b" "c" "d.txt")
  => "a/b/c/d.txt")

(deftest dx-file-normalizes-backslashes ()
  (dx-file "C:\\Users\\x\\y.java")
  => "C:/Users/x/y.java")

(deftest dx-probe-build-resolves-config ()
  "java サンプルで build.l の mvn compile が解決できる"
  (project-default-build-command
   (dx-join (dx-test-samples-root) "java"))
  => "mvn compile")
