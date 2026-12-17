//! Over the real internet: two ends that know nothing but the same two secrets.

use shoooot_far::{Answering, Calling};
use std::{io::{Read, Write}, net::{TcpListener, TcpStream}, thread, time::{Duration, Instant}};

/// Stands in for the app on the computer: says back whatever it hears.
fn echo() -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || for app in listener.incoming() {
        thread::spawn(move || { let mut app = app.unwrap(); let mut copy = app.try_clone().unwrap(); let _ = std::io::copy(&mut app, &mut copy); let _ = app.shutdown(std::net::Shutdown::Write); });
    });
    port
}

fn secret() -> [u8; 32] { iroh::SecretKey::generate().to_bytes() }

fn dial(port: u16) -> TcpStream {
    let line = TcpStream::connect(("127.0.0.1", port)).unwrap();
    line.set_read_timeout(Some(Duration::from_secs(60))).unwrap();
    line
}

#[test]
#[ignore = "uses the internet"]
fn carries_both_ways_and_keeps_strangers_out() {
    let (name, pass) = (secret(), secret());
    let computer = Answering::start(name, pass, echo()).unwrap();
    assert!(computer.is_reachable(Duration::from_secs(20)), "never got online");
    let start = Instant::now();
    let phone = Calling::start(name, Duration::from_secs(30)).unwrap();
    println!("connected in {:?}, direct: {}", start.elapsed(), phone.is_direct());

    for size in [1000, 300_000, 4_000_000, 10_000_000] {
        let start = Instant::now();
        let sent: Vec<u8> = (0..size).map(|i| (i * 31 % 251) as u8).collect();
        let mut line = dial(phone.port());
        let mut writing = line.try_clone().unwrap();
        let bytes = sent.clone();
        let writer = thread::spawn(move || { writing.write_all(&pass).unwrap(); writing.write_all(&bytes).unwrap(); writing.shutdown(std::net::Shutdown::Write).unwrap(); });
        let mut back = Vec::new();
        line.read_to_end(&mut back).unwrap();
        writer.join().unwrap();
        assert!(back == sent, "came back different");
        println!("{size} bytes there and back in {:?}, direct: {}", start.elapsed(), phone.is_direct());
    }

    let mut stranger = dial(phone.port());
    stranger.write_all(&[7; 32]).unwrap();
    let _ = stranger.write_all(b"let me in");
    let mut heard = Vec::new();
    let _ = stranger.read_to_end(&mut heard);
    assert!(heard.is_empty(), "a stranger got an answer");
    thread::sleep(Duration::from_millis(500));
    assert!(!phone.is_open(), "a stranger was kept on the line");
    phone.stop();

    computer.stop();
    assert!(Calling::start(name, Duration::from_secs(6)).is_err(), "answered after it was stopped");
}
