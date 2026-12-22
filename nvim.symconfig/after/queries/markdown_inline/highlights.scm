; extends
;
; NOTE: The wiki_link queries below require the forked markdown_inline parser
; that plugins.vim configures.

; Conceal inline HTML comments
((html_tag) @comment
  (#lua-match? @comment "^<!%-%-")
  (#md-comments-concealed?)
  (#set! conceal "")
  (#set! priority 101))

; Highlight revealed inline HTML comments
((html_tag) @comment
  (#lua-match? @comment "^<!%-%-")
  (#not-md-comments-concealed?)
  (#set! priority 101))

; Wikilinks: conceal [[ and ]] brackets
(wiki_link
  ["[" "]"] @markup.link
  (#set! conceal ""))

; [[slug|title]]: conceal destination and pipe, show only title
(wiki_link
  (link_destination) @markup.link
  (link_text)
  (#set! conceal ""))

(wiki_link
  "|" @markup.link
  (#set! conceal ""))

; Style visible wiki link text
(wiki_link
  [
    (link_text)
    (link_destination)
  ] @markup.link.label)
