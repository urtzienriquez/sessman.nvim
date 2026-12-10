if exists("b:current_syntax")
  finish
endif

syn match sessmanHeader  /^\%(Session\|Project\|Help\):/ nextgroup=sessmanValue skipwhite
syn match sessmanValue   /.*/ contained contains=sessmanAutosave
syn match sessmanAutosave /(autosave)$/ contained
syn match sessmanSection /^Sessions\ze (\d\+)$/ nextgroup=sessmanCount skipwhite
syn match sessmanCount   /(\d\+)/ contained
" Entries: "  name  details"
syn match sessmanDetail  /\s\{2}\zs\%(here\|not saved\|\d\+[mhd] ago\|just now\)\%(,.*\)\?$/ contains=sessmanCurrent,sessmanNotSaved
syn match sessmanCurrent /\<here\>/ contained
syn match sessmanNotSaved /\<not saved\>/ contained

hi def link sessmanHeader   Label
hi def link sessmanValue    Directory
hi def link sessmanAutosave Comment
hi def link sessmanSection  PreProc
hi def link sessmanCount    Comment
hi def link sessmanDetail   Comment
hi def link sessmanCurrent  DiagnosticOk
hi def link sessmanNotSaved WarningMsg

let b:current_syntax = "sessman"
