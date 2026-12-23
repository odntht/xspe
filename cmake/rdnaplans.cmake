# SPDX-License-Identifier: GPL-3.0-or-later
# xspe_rdna_plan_files(OUT file ...): the files of src/isa/rdna that grv's plans are proved on (cmake/grvrdna.lisp), of a
# build whose model's files are given. The forms have RDNA 2's names (src/isel/rdnaforms.lisp). A GFX9 card (Vega) has
# other names for some and takes the same plans, its own names put in when the code is written (src/isa/rdna/encode.lisp,
# RDNA-GFX-SYM): its plans are proved on RDNA 2's tables.
function(xspe_rdna_plan_files out)
    set(files ${ARGN})
    if(files MATCHES "/gen/sem-gfx9\\.lisp")
        list(TRANSFORM files REPLACE "/model/gfx9[0-9a-f]+\\.lisp$" "/model/gfx1036.lisp")
        list(TRANSFORM files REPLACE "/gen/(fmt-|sem-|unread-|)gfx9\\.lisp$" "/gen/\\1rdna2.lisp")
    endif()
    set(${out} ${files} PARENT_SCOPE)
endfunction()
