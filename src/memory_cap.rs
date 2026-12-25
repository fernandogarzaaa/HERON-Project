//! A limit on the memory one process may use, for the process that reads documents from anywhere.
//!
//! The system's own limits do not hold everywhere (macOS ignores the one on address space), so the
//! allocator counts. Until [`Capped::limit`] is called it only passes requests on.

use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicIsize, Ordering::Relaxed};

pub struct Capped {
    /// Zero: no limit, and nothing is counted.
    most: AtomicIsize,
    /// In use since the limit was set. Giving back older memory can take it below zero.
    used: AtomicIsize,
}

impl Capped {
    pub const fn new() -> Self {
        Capped { most: AtomicIsize::new(0), used: AtomicIsize::new(0) }
    }

    /// From now on, a request that takes this process past `bytes` more fails, which ends the process.
    pub fn limit(&self, bytes: usize) {
        self.most.store(isize::try_from(bytes).unwrap_or(isize::MAX), Relaxed);
    }

    /// Count `more` bytes. False, with nothing counted, when they are too many.
    fn take(&self, more: usize) -> bool {
        let most = self.most.load(Relaxed);
        if most == 0 {
            return true;
        }
        // A layout is never larger than isize::MAX.
        let more = more as isize;
        let fits = self.used.fetch_add(more, Relaxed).saturating_add(more) <= most;
        if !fits {
            self.used.fetch_sub(more, Relaxed);
        }
        fits
    }

    fn give_back(&self, less: usize) {
        if self.most.load(Relaxed) != 0 {
            self.used.fetch_sub(less as isize, Relaxed);
        }
    }
}

impl Default for Capped {
    fn default() -> Self {
        Self::new()
    }
}

// SAFETY: every request goes to the system's allocator unchanged, or fails with a null pointer as
// the trait allows. Counting uses atomics only and never allocates.
unsafe impl GlobalAlloc for Capped {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        if !self.take(layout.size()) {
            return std::ptr::null_mut();
        }
        let at = unsafe { System.alloc(layout) };
        if at.is_null() {
            self.give_back(layout.size());
        }
        at
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        if !self.take(layout.size()) {
            return std::ptr::null_mut();
        }
        let at = unsafe { System.alloc_zeroed(layout) };
        if at.is_null() {
            self.give_back(layout.size());
        }
        at
    }

    unsafe fn dealloc(&self, at: *mut u8, layout: Layout) {
        unsafe { System.dealloc(at, layout) };
        self.give_back(layout.size());
    }

    unsafe fn realloc(&self, at: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        let more = size.saturating_sub(layout.size());
        if !self.take(more) {
            return std::ptr::null_mut();
        }
        let moved = unsafe { System.realloc(at, layout, size) };
        // What was not needed after all, or what shrinking freed.
        self.give_back(if moved.is_null() { more } else { layout.size().saturating_sub(size) });
        moved
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_past_the_limit_fail_and_freed_memory_counts_again() {
        let memory = Capped::new();
        let kilobyte = Layout::from_size_align(1024, 8).unwrap();
        // SAFETY: each block is freed once, with the layout it has.
        unsafe {
            let before = memory.alloc(kilobyte);
            memory.limit(3000);
            let (a, b) = (memory.alloc(kilobyte), memory.alloc_zeroed(kilobyte));
            assert!(!a.is_null() && !b.is_null());
            assert!(memory.alloc(kilobyte).is_null());
            assert!(memory.realloc(a, kilobyte, 4096).is_null(), "the block stays as it was");
            memory.dealloc(b, kilobyte);
            let a = memory.realloc(a, kilobyte, 2048);
            assert!(!a.is_null());
            memory.dealloc(a, Layout::from_size_align(2048, 8).unwrap());
            assert_eq!(memory.used.load(Relaxed), 0);
            memory.dealloc(before, kilobyte);
        }
    }
}
