//! Where a phone on the same network can find this computer.

use std::{collections::HashSet, fs, net::IpAddr, path::Path};

/// This computer's own addresses on networks a phone can be on, Wi-Fi first, then its name.
pub fn find() -> Vec<String> {
    let routed = routed_interfaces();
    let mut networks: Vec<(String, String)> = if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter(|interface| !interface.is_loopback() && !is_virtual(&interface.name))
        .filter_map(|interface| match interface.ip() {
            IpAddr::V4(address) if !address.is_link_local() => Some((interface.name.clone(), address.to_string())),
            _ => None,
        })
        .collect();
    // A network with a router is one a phone can be on. Those between this computer and its own
    // virtual machines have none. A phone's hotspot counts as a router too.
    if networks.iter().any(|(name, _)| routed.contains(name)) {
        networks.retain(|(name, _)| routed.contains(name));
    }
    networks.sort_by_key(|(name, _)| !Path::new("/sys/class/net").join(name).join("wireless").exists());
    let mut hosts: Vec<String> = networks.into_iter().map(|(_, address)| address).take(4).collect();
    // The name keeps working when the router hands out a new address.
    if !hosts.is_empty() {
        hosts.push(format!("{}.local", host_name()));
    }
    hosts
}

fn is_virtual(name: &str) -> bool {
    ["docker", "br-", "veth", "virbr", "vmnet", "vboxnet", "tun", "tap", "wg", "tailscale", "zt", "lxc", "lxd", "podman", "cni", "flannel"]
        .iter()
        .any(|start| name.starts_with(start))
}

/// Interfaces with a default route.
fn routed_interfaces() -> HashSet<String> {
    fs::read_to_string("/proc/net/route")
        .unwrap_or_default()
        .lines()
        .skip(1)
        .filter_map(|line| {
            let mut columns = line.split_whitespace();
            let name = columns.next()?;
            (columns.next()? == "00000000").then(|| name.to_string())
        })
        .collect()
}

pub fn host_name() -> String {
    fs::read_to_string("/proc/sys/kernel/hostname").map(|name| name.trim().to_string()).unwrap_or_else(|_| "linux".into())
}

/// What people call this computer: its pretty name if it has one.
pub fn computer_name() -> String {
    fs::read_to_string("/etc/machine-info")
        .ok()
        .and_then(|info| {
            info.lines().find_map(|line| line.strip_prefix("PRETTY_HOSTNAME=").map(|name| name.trim_matches('"').trim().to_string()))
        })
        .filter(|name| !name.is_empty())
        .unwrap_or_else(host_name)
}
