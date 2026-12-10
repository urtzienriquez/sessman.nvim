if exists("b:current_syntax")
  finish
endif

syn match sessmanHeader  /^\%(Session\|Project\|Help\):/ nextgroup=sessmanValue skipwhite
syn match sessmanValue   /.*/ contained contains=sessmanAutosave
syn match sessmanAutosave /(autosave)$/ contained
" Groups: a project's path, or global / Unnamed / ssh
syn match sessmanProject /^[~/].*$/
syn match sessmanSection /^\%(global\|Unnamed\|ssh\)$/
" Entries: "  name  details"; an unnamed nvim's name is its directory
syn match sessmanNoSession /^  \zs[~/]\S*/
syn match sessmanSsh     /^  \zsssh:\/\/\S\+/
syn match sessmanDetail  /\s\{2}\zs\%(here\|open\|detached\|folder gone\|not saved\|\d\+[mhd] ago\|just now\|in \S\+\)\%(,.*\)\?$/ contains=sessmanCurrent,sessmanOpen,sessmanNotSaved,sessmanMissing
syn match sessmanCurrent /\<here\>/ contained
syn match sessmanOpen    /\<open\>/ contained
syn match sessmanNotSaved /\<not saved\>/ contained
syn match sessmanMissing /\<folder gone\>/ contained

hi def link sessmanHeader   Label
hi def link sessmanValue    Directory
hi def link sessmanAutosave Comment
hi def link sessmanSection  PreProc
hi def link sessmanProject  Directory
hi def link sessmanSsh      Directory
hi def link sessmanNoSession Comment
hi def link sessmanDetail   Comment
hi def link sessmanCurrent  DiagnosticOk
hi def link sessmanOpen     DiagnosticInfo
hi def link sessmanNotSaved WarningMsg
hi def link sessmanMissing  ErrorMsg

let b:current_syntax = "sessman"
