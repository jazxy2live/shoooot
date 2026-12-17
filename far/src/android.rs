//! What the phone app calls. See `Far.kt`.

use crate::Calling;
use jni::{
    EnvUnowned,
    errors::LogErrorAndDefault,
    objects::{JByteArray, JClass, JObject, JString},
    sys::{jboolean, jint, jlong},
};
use std::{sync::Mutex, time::Duration};

/// Lets iroh ask Android which DNS servers the current network uses. Called once.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_prepare<'local>(
    mut env: EnvUnowned<'local>, _class: JClass<'local>, context: JObject<'local>,
) {
    #[cfg(target_os = "android")]
    env.with_env(|env| -> jni::errors::Result<()> {
        let context = env.new_global_ref(&context)?;
        let machine = env.get_java_vm()?;
        // SAFETY: both stay valid for as long as the app runs, since the reference is never let go.
        unsafe { ndk_context::initialize_android_context(machine.get_raw().cast(), context.as_raw().cast()) };
        std::mem::forget(context);
        Ok(())
    })
    .resolve::<LogErrorAndDefault>();
    #[cfg(not(target_os = "android"))]
    let _ = (&mut env, context);
}

static PROBLEM: Mutex<String> = Mutex::new(String::new());

/// Why `start` last returned 0.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_problem<'local>(
    mut env: EnvUnowned<'local>, _class: JClass<'local>,
) -> JString<'local> {
    let problem = PROBLEM.lock().map(|problem| problem.clone()).unwrap_or_default();
    env.with_env(|env| -> jni::errors::Result<_> { env.new_string(problem) }).resolve::<LogErrorAndDefault>()
}

/// Returns 0 if the computer can't be reached.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_start<'local>(
    mut env: EnvUnowned<'local>, _class: JClass<'local>, secret: JByteArray<'local>, milliseconds: jlong,
) -> jlong {
    env.with_env(|env| -> jni::errors::Result<jlong> {
        let Ok(secret) = <[u8; 32]>::try_from(env.convert_byte_array(&secret)?) else { return Ok(0) };
        let within = Duration::from_millis(milliseconds.max(0) as u64);
        Ok(match Calling::start(secret, within) {
            Ok(calling) => Box::into_raw(Box::new(calling)) as jlong,
            Err(error) => {
                if let Ok(mut problem) = PROBLEM.lock() { *problem = error.to_string() }
                0
            }
        })
    })
    .resolve::<LogErrorAndDefault>()
}

/// # Safety
/// The app only passes what `start` gave it, and nothing after `stop`.
unsafe fn calling<'a>(far: jlong) -> &'a Calling {
    // SAFETY: promised by the caller.
    unsafe { &*(far as *const Calling) }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_port(_env: EnvUnowned, _class: JClass, far: jlong) -> jint {
    // SAFETY: see `calling`.
    unsafe { calling(far) }.port().into()
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_isDirect(_env: EnvUnowned, _class: JClass, far: jlong) -> jboolean {
    // SAFETY: see `calling`.
    unsafe { calling(far) }.is_direct().into()
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_shoooot_app_Far_stop(_env: EnvUnowned, _class: JClass, far: jlong) {
    // SAFETY: the app lets go of it here.
    unsafe { Box::from_raw(far as *mut Calling) }.stop();
}
