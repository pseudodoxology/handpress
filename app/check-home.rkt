#lang racket/base
;;; Required ahead of the window by check.rkt, so that a check keeps its
;;; settings in a folder of its own and never touches the user's.
(require racket/file)
(provide tmp)
(define tmp (make-temporary-file "handpress-window~a" 'directory))
(void (putenv "HANDPRESS_HOME" (path->string tmp)))
