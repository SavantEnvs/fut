// Leak detection off for every fuzz/standalone binary (SPEC §6.2 item 15): fut's AST is held by
// shared_ptr cycles that are never freed (the CLI simply exits), so every input "leaks".
extern "C" int __lsan_is_turned_off() { return 1; }
