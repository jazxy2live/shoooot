//! What the Mac and Windows apps call. See `mac/Sources/CShoooootFar/include/shoooot_far.h`.

use crate::Answering;
use std::{slice, time::Duration};

/// # Safety
/// `secret` and `pass` each point to 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shoooot_far_start(secret: *const u8, pass: *const u8, port: u16) -> *mut Answering {
    if secret.is_null() || pass.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: promised by the caller.
    let (secret, pass) = unsafe { (slice::from_raw_parts(secret, 32), slice::from_raw_parts(pass, 32)) };
    let started = std::panic::catch_unwind(|| {
        Answering::start(secret.try_into().expect("is 32 bytes"), pass.try_into().expect("is 32 bytes"), port).ok()
    });
    match started {
        Ok(Some(answering)) => Box::into_raw(Box::new(answering)),
        _ => std::ptr::null_mut(),
    }
}

/// # Safety
/// `far` came from `shoooot_far_start` and hasn't been stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shoooot_far_is_reachable(far: *const Answering, milliseconds: u32) -> bool {
    // SAFETY: promised by the caller.
    unsafe { far.as_ref() }.is_some_and(|far| far.is_reachable(Duration::from_millis(milliseconds.into())))
}

/// # Safety
/// `far` came from `shoooot_far_start`, and isn't used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn shoooot_far_stop(far: *mut Answering) {
    if !far.is_null() {
        // SAFETY: promised by the caller.
        unsafe { Box::from_raw(far) }.stop();
    }
}
