" ============================================================
" .vimrc — Kubernetes YAML editing for CKAD / CKA / CKS
" Pure vanilla Vim settings only — no plugins, no plugin manager.
" Safe to paste into a fresh exam VM (Linux) or Windows PowerShell Vim.
" ============================================================


" ------------------------------------------------------------
" 1. CORE BEHAVIOR
" ------------------------------------------------------------
set nocompatible              " Use Vim defaults, not old vi defaults
syntax on                     " Syntax highlighting (helps spot bad YAML fast)
filetype plugin indent on     " Load filetype-specific plugins/indent rules


" ------------------------------------------------------------
" 2. INDENTATION — the #1 source of YAML pain
" ------------------------------------------------------------
set tabstop=2                 " A tab character displays as 2 spaces
set shiftwidth=2              " >> / << / >/< shifts by 2 spaces
set softtabstop=2             " Tab key inserts/removes 2 spaces
set expandtab                 " Always insert spaces, never real tabs
set autoindent                " Copy indent from current line to next
" NOTE: do NOT enable 'smartindent' or 'cindent' — both add C-style
" indentation logic that corrupts YAML structure.

" Belt-and-braces: force these again specifically for YAML files,
" in case a system-wide ftplugin overrides the global settings above.
augroup yaml_indent
  autocmd!
  autocmd FileType yaml setlocal ts=2 sts=2 sw=2 expandtab autoindent
  " Don't yank indented '#' comments to column 0 (default C-style indentkeys behavior)
  autocmd FileType yaml setlocal indentkeys-=0#
  autocmd FileType yaml setlocal foldmethod=indent
  autocmd FileType yaml setlocal foldlevel=99
augroup END


" ------------------------------------------------------------
" 3. PASTE HANDLING — prevents the "staircase" indentation bug
" ------------------------------------------------------------
set pastetoggle=<F2>          " Press F2 before pasting from outside Vim,
                               " press F2 again after, to resume normal typing.

" Clipboard integration (only if this Vim build supports it — many
" minimal exam VMs use vim-tiny without +clipboard, so this is guarded).
if has('clipboard')
  if has('win32') || has('win64')
    set clipboard=unnamed       " Windows practice machine
  else
    set clipboard=unnamedplus   " Linux exam VM
  endif
endif


" ------------------------------------------------------------
" 4. SEARCH
" ------------------------------------------------------------
set incsearch                 " Show matches as you type
set hlsearch                  " Highlight all matches
set ignorecase                " Case-insensitive search...
set smartcase                 " ...unless the search has an uppercase letter


" ------------------------------------------------------------
" 5. VISUAL AIDS — spot problems in a manifest at a glance
" ------------------------------------------------------------
set number                    " Show absolute line numbers
set ruler                     " Show cursor position in status line
set laststatus=2              " Always show the status line
set showcmd                   " Show partial commands as you type them
set showmatch                 " Briefly jump to matching bracket/paren
set scrolloff=5                " Keep 5 lines of context above/below cursor

" Reveal tabs and trailing whitespace — both are invisible YAML killers
set listchars=tab:>-,trail:.,extends:>,precedes:<
" 'list' starts off; toggle with F6, same idea as pastetoggle for 'paste'
nnoremap <F6> :set list!<CR>

" Highlight trailing whitespace explicitly in red (common paste artifact)
highlight ExtraWhitespace ctermbg=red guibg=red
autocmd ColorScheme * highlight ExtraWhitespace ctermbg=red guibg=red
autocmd BufWinEnter * match ExtraWhitespace /\s\+$/
autocmd InsertLeave * match ExtraWhitespace /\s\+$/


" ------------------------------------------------------------
" 6. EDITING BEHAVIOR
" ------------------------------------------------------------
set backspace=indent,eol,start   " Backspace works over everything in Insert mode
set wildmenu                     " Command-line tab-completion menu
set wildmode=list:longest        " Complete to longest common match first
set ttimeoutlen=50               " Faster Esc response (no lag leaving Insert mode)
set hidden                       " Allow switching buffers without saving first


" ------------------------------------------------------------
" 7. SAFETY — avoid losing work under exam time pressure
" ------------------------------------------------------------
set nobackup
set nowritebackup
set noswapfile
" Swapfiles/backups can fail or clutter read-only/system directories
" (e.g. /etc/kubernetes/manifests) — disabled for a cleaner exam workflow.
" Remember to save deliberately with :w, and prefer :confirm q over :q!
" when discarding changes.



" ------------------------------------------------------------
" 8. FOLDING — optional, helps navigate very long multi-doc manifests
" ------------------------------------------------------------
set foldmethod=indent
set foldlevel=99              " Start fully unfolded — nothing hidden by default


" ------------------------------------------------------------
" 9. CONVENIENCE MAPPINGS
" ------------------------------------------------------------
" Leader key
let mapleader = ","

" Quick re-indent of the whole file
nnoremap <leader>= gg=G

" Quick yamllint check of the current file (if yamllint is installed)
nnoremap <leader>y :!yamllint %<CR>

" Quick kubectl dry-run validation of the current file
nnoremap <leader>k :!kubectl apply --dry-run=client -f %<CR>

" Toggle line numbers on/off (useful when copy-pasting output elsewhere)
nnoremap <leader>n :set number!<CR>

" Clear search highlight
nnoremap <leader><space> :nohlsearch<CR>


" ------------------------------------------------------------
" 10. MULTI-DOCUMENT YAML HELP (files with --- separators)
" ------------------------------------------------------------
" Jump to next / previous "---" document separator
nnoremap ]d /^---<CR>
nnoremap [d ?^---<CR>


inoremap <C-s> :wq<CR>

" ============================================================
" End of .vimrc
" ============================================================

" Highlight to the end of the file with Ctrl+End
vmap <C-End> G

" Highlight to the beginning of the file with Ctrl+Home
vmap <C-Home> gg



" Keep the search highlights visible, but make it easy to clear them
set hlsearch
nnoremap <Esc><Esc> :noh<CR>
