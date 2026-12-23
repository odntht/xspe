# SPDX-License-Identifier: GPL-3.0-or-later
# Whether a build uses the plan set that it has (cmake/planset.cmake), and what it says of it. A set's plan holds, but only
# a search finds what a new tile or a new price makes cheaper: so a tree whose own work is in the files that decide it
# (xspe_plan_set_judges) searches. In a tree whose own work is in the guest's instructions (xspe_plan_set_guests), the plan
# of one that changed does not hold and is searched, but "no plan" may be no longer so: there the set is taken without
# its refusals, and what it has no plan for is searched too. Own work is what differs between the nearest commit of a
# remote's main and the working tree.
#   cmake -DVARS=<planset.cmake's words> -P plansetuse.cmake
# is the build's step: it runs again when one of those files is another, and writes ctil's options for the searches and
# the set's name for the kit, each only when it changes.
cmake_minimum_required(VERSION 3.28)

# xspe_plan_set_git(<var> <arg>...): what git says of the source tree, in <var>; <var>_rc its exit code
function(xspe_plan_set_git var)
    execute_process(COMMAND ${xspe_plan_set_git} -C ${xspe_plan_set_src} ${ARGN}
        OUTPUT_VARIABLE out ERROR_QUIET RESULT_VARIABLE rc OUTPUT_STRIP_TRAILING_WHITESPACE)
    string(REPLACE "\n" ";" out "${out}")
    set(${var} "${out}" PARENT_SCOPE)
    set(${var}_rc "${rc}" PARENT_SCOPE)
endfunction()

# xspe_plan_set_own(<var> <file>...): the first of the files that this tree has changed itself; empty when none, or where git
# or a remote's main is not there to say it
function(xspe_plan_set_own var)
    set(${var} "" PARENT_SCOPE)
    if(NOT xspe_plan_set_git OR NOT ARGN)
        return()
    endif()
    xspe_plan_set_git(mains for-each-ref "--format=%(objectname)" "refs/remotes/*/main")
    if(NOT mains)
        return()
    endif()
    xspe_plan_set_git(base merge-base HEAD ${mains})
    if(NOT base)
        return()
    endif()
    list(GET base 0 base)
    xspe_plan_set_git(own diff --name-only ${base} -- ${ARGN})
    if(NOT own)
        xspe_plan_set_git(own ls-files --others --exclude-standard -- ${ARGN})
    endif()
    if(own)
        list(GET own 0 own)
        set(${var} "${own}" PARENT_SCOPE)
    endif()
endfunction()

# xspe_plan_set_age(<var>): how far the set's commit is behind HEAD, and whether a plan may have become dearer since
function(xspe_plan_set_age var)
    set(${var} "" PARENT_SCOPE)
    if(NOT xspe_plan_set_git OR NOT xspe_plan_set_commit)
        return()
    endif()
    xspe_plan_set_git(held merge-base --is-ancestor ${xspe_plan_set_commit} HEAD)
    if(NOT held_rc EQUAL 0)
        set(${var} "; its commit is not in this tree's history: a plan of it may be dearer than a search would find" PARENT_SCOPE)
        return()
    endif()
    xspe_plan_set_git(behind rev-list --count ${xspe_plan_set_commit}..HEAD)
    if(behind EQUAL 0)
        return()
    endif()
    set(text "; it is ${behind} commits behind this tree")
    if(behind EQUAL 1)
        set(text "; it is 1 commit behind this tree")
    endif()
    xspe_plan_set_git(new diff --name-only ${xspe_plan_set_commit} HEAD -- ${xspe_plan_set_judges} ${xspe_plan_set_guests})
    if(new)
        list(GET new 0 new)
        string(APPEND text ", and ${new} changed since: a plan of it may be dearer than a search would find, or missing")
    endif()
    set(${var} "${text}" PARENT_SCOPE)
endfunction()

# xspe_plan_set_plans(<dir>): <xspe_plan_set> without its refusals in the folder DIR: a set's file is ((plan...) refusal...), and
# a refusal is (name "why"), a form that no plan has: a text in a plan is a call's, (:call name "c_name" ...)
function(xspe_plan_set_plans dir)
    file(REMOVE_RECURSE ${dir})
    file(MAKE_DIRECTORY ${dir})
    file(GLOB files ${xspe_plan_set}/*.lisp)
    foreach(f IN LISTS files)
        file(READ ${f} text)
        string(REGEX MATCH " \\(ISA[^ ()\"]* \"" first "${text}")
        if(first)
            string(FIND "${text}" "${first}" at)
            string(SUBSTRING "${text}" 0 ${at} text)
            string(APPEND text ")\n")
        endif()
        get_filename_component(name ${f} NAME)
        file(WRITE ${dir}/${name} "${text}")
    endforeach()
endfunction()

# xspe_plan_set_write(): the two files, by <xspe_plan_set> and <xspe_plan_set_name>
function(xspe_plan_set_write)
    set(options "${xspe_plan_set_options}")
    set(name nil)
    if(xspe_plan_set)
        string(APPEND options "--set \"plan-set=${xspe_plan_set}\"\n")
        set(name "\"${xspe_plan_set_name}\"")
    endif()
    file(CONFIGURE OUTPUT ${xspe_plan_set_rsp} CONTENT "${options}")
    file(CONFIGURE OUTPUT ${xspe_plan_set_lisp} @ONLY CONTENT [[;;;; planset.lisp - the plan set of this build's kit (cmake/planset.cmake). GENERATED.
(in-package :core)
(defmodel plan-set :role :facts :name @name@)
]])
endfunction()

# xspe_plan_set_guest_work(): <xspe_plan_set> as it is, or without its refusals where this tree changes a guest's instructions,
# and <xspe_plan_set_guest_say>, what to say of that
function(xspe_plan_set_guest_work)
    set(xspe_plan_set_guest_say "" PARENT_SCOPE)
    xspe_plan_set_own(own ${xspe_plan_set_guests})
    if(own)
        xspe_plan_set_plans(${xspe_plan_set_lisp}.plans)
        set(xspe_plan_set ${xspe_plan_set_lisp}.plans PARENT_SCOPE)
        set(xspe_plan_set_guest_say "; this tree changes ${own}, so what the set has no plan for is searched here too" PARENT_SCOPE)
    endif()
endfunction()

set(xspe_plan_set_own_say
    "this tree changes it, and a set would hide what that makes cheaper (XSPE_PLAN_SET=<folder> takes one all the same)")

if(DEFINED VARS)
    include(${VARS})
    if(xspe_plan_set AND XSPE_PLAN_SET STREQUAL "auto")
        xspe_plan_set_own(own ${xspe_plan_set_judges})
        if(own)
            message("Plan set: none now, every plan is searched here: ${own}: ${xspe_plan_set_own_say}")
            set(xspe_plan_set "")
        else()
            xspe_plan_set_guest_work()
            if(xspe_plan_set_guest_say)
                message("Plan set: ${xspe_plan_set_name}${xspe_plan_set_guest_say}")
            endif()
        endif()
    endif()
    xspe_plan_set_write()
endif()
