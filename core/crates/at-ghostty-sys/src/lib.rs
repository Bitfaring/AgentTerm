//! Raw bindings to libghostty-vt 1.1.0. Safe wrappers are in `at-vt`.
#![allow(
    non_upper_case_globals,
    non_camel_case_types,
    non_snake_case,
    dead_code,
    clippy::all
)]

include!(concat!(env!("OUT_DIR"), "/bindings.rs"));
