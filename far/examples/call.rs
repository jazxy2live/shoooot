//! Opens the way to a computer for `protocol/fake-phone.mjs`. Reads the 32 byte secret, prints the port
//! that leads there, and keeps it open until its input ends.

use std::{io::{Read, stdin}, time::Duration};

fn main() {
    let mut secret = [0; 32];
    stdin().read_exact(&mut secret).expect("32 bytes of secret");
    match shoooot_far::Calling::start(secret, Duration::from_secs(40)) {
        Ok(calling) => {
            println!("{} {}", calling.port(), if calling.is_direct() { "directly" } else { "through a relay" });
            let _ = stdin().read_to_end(&mut Vec::new());
            calling.stop();
        }
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(1);
        }
    }
}
