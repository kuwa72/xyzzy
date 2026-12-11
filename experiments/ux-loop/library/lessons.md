# Improvement library

Evidence-supported lessons accumulated by the ux-loop. The proposer reads this
before editing the candidate config; the reflector appends after each adopted
or rejected iteration.

Format per entry:

    ## <iteration id> — adopted|rejected
    - change: one line
    - evidence: which task/metric moved
    - lesson: what to keep doing / never do again

## iter-001 — rejected
- change: require imenu/grep/wsl/dabbrev; set *find-errors-find-buffers* t
- evidence: checks 9/10 unchanged, mean_ux 3.7 -> 3.6
- lesson: `next-error` fails even with find-buffers on. Root cause is in
  lisp/errors.l, not config: goto-error pops the current error onto
  *rerror-list* before visiting it, so with exactly one error (T02's
  fixture) rebuild-error-list returns empty and C-x ` reports
  "これ以上エラーはありません". With 3 hits (T03) it jumps but skips the
  first hit. Config cannot fix this; it needs a product patch.
- resolution: the product patch landed in the same commit series (issue #410,
  released in 0.10.0): goto-error now moves only *shown* entries to
  *rerror-list* (*error-shown-p*), the wrap path of first-error builds the
  list when empty, and build-error-list scans from point-min. Verified
  against topic/fix-next-error-single: unittest/errors-tests.l is 16/16 on
  the fixed lisp/errors.l and 1/16 with the pre-#410 errors.l loaded, and
  the pty-driven T02/T03 tasks pass 3/3 checks each (C-x ` lands on the
  error line with a single error present). Treat this lesson as historical:
  do not propose a product patch for it again.
