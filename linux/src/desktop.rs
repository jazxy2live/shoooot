//! Shoooot's place on the desktop: its entry among the apps, its icon, and starting at login.

use std::{
    env, fs, io,
    path::{Path, PathBuf},
};

pub const APP_ID: &str = "io.github.jazxy2live.Shoooot";

fn home() -> PathBuf {
    env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/tmp"))
}

fn xdg(variable: &str, fallback: &str) -> PathBuf {
    env::var_os(variable).map(PathBuf::from).filter(|path| path.is_absolute()).unwrap_or_else(|| home().join(fallback))
}

/// Where Shoooot keeps its key and what has arrived.
pub fn data_home() -> PathBuf {
    xdg("XDG_DATA_HOME", ".local/share").join("shoooot")
}

pub fn exe() -> PathBuf {
    env::current_exe().unwrap_or_else(|_| PathBuf::from("shoooot"))
}

/// Next to the program: the setup page, the icon, the notices.
pub fn beside_exe(name: &str) -> PathBuf {
    exe().parent().map(|folder| folder.join(name)).unwrap_or_else(|| PathBuf::from(name))
}

fn quoted(path: &Path) -> String {
    let text = path.to_string_lossy();
    format!("\"{}\"", text.replace('\\', "\\\\").replace('"', "\\\"").replace('`', "\\`").replace('$', "\\$"))
}

/// Puts Shoooot among the apps, with its icon, and `shoooot` on the command line.
pub fn install() -> io::Result<()> {
    let share = xdg("XDG_DATA_HOME", ".local/share");
    let exe = exe();
    let icons = share.join("icons/hicolor/256x256/apps");
    fs::create_dir_all(&icons)?;
    fs::copy(beside_exe("shoooot.png"), icons.join(format!("{APP_ID}.png")))?;
    let applications = share.join("applications");
    fs::create_dir_all(&applications)?;
    let run = quoted(&exe);
    fs::write(
        applications.join(format!("{APP_ID}.desktop")),
        format!(
            "[Desktop Entry]\nType=Application\nName=Shoooot\nGenericName=Phone transfer\n\
             Comment=Photos, files and links between your phone and this computer\n\
             Exec={run}\nIcon={APP_ID}\nTerminal=false\nCategories=Utility;Network;FileTransfer;\n\
             Keywords=phone;android;share;send;screenshot;photos;transfer;\nStartupWMClass=Shoooot\nSingleMainWindow=true\n\
             Actions=send;show;\n\n\
             [Desktop Action send]\nName=Send to phone\nExec={run} --send\n\n\
             [Desktop Action show]\nName=Show everything\nExec={run} --show\n"
        ),
    )?;
    let bin = home().join(".local/bin");
    if fs::create_dir_all(&bin).is_ok() {
        let link = bin.join("shoooot");
        let _ = fs::remove_file(&link);
        let _ = std::os::unix::fs::symlink(&exe, &link);
    }
    // Starting at login carries on after an update, pointing at the new copy.
    if starts_at_login() {
        set_starts_at_login(true)?;
    }
    Ok(())
}

fn autostart_entry() -> PathBuf {
    xdg("XDG_CONFIG_HOME", ".config").join("autostart").join(format!("{APP_ID}.desktop"))
}

pub fn starts_at_login() -> bool {
    fs::read_to_string(autostart_entry()).is_ok_and(|entry| !entry.contains("Hidden=true"))
}

pub fn set_starts_at_login(is_on: bool) -> io::Result<()> {
    let entry = autostart_entry();
    if !is_on {
        return match fs::remove_file(&entry) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
            _ => Ok(()),
        };
    }
    fs::create_dir_all(entry.parent().expect("has a folder"))?;
    fs::write(
        &entry,
        format!(
            "[Desktop Entry]\nType=Application\nName=Shoooot\nComment=Photos, files and links between your phone and this computer\n\
             Exec={} --background\nIcon={APP_ID}\nTerminal=false\nX-GNOME-Autostart-enabled=true\n",
            quoted(&exe())
        ),
    )
}
