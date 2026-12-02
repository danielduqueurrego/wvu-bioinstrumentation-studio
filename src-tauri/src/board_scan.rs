//! Finds connected Arduino UNO R4 WiFi boards in the system's USB serial-port
//! list, without Arduino CLI. Read-only: no port is opened.
//!
//! Windows finds boards with Arduino CLI (`board list`), as every earlier
//! version did. The macOS version includes no Arduino tools, so it uses this
//! scan instead.
//!
//! A board is an Arduino USB device in either of the UNO R4 WiFi's two USB
//! modes: the WVU firmware's native port or the ESP32 upload bridge (the
//! identities `firmware_workflow` uses). macOS lists every serial device
//! twice, as a call-out device (`/dev/cu.*`) and a dial-in device
//! (`/dev/tty.*`). Only the call-out device is kept: opening a dial-in device
//! can wait for a carrier signal, and Arduino CLI names the call-out device.
use crate::arduino_cli::{BoardInfo, UNO_R4_WIFI_FQBN};
use crate::firmware_workflow::{ARDUINO_USB_VID, ESP32_BRIDGE_PID, NATIVE_USB_PID};
use serialport::{SerialPortInfo, SerialPortType};

const BOARD_NAME: &str = "Arduino UNO R4 WiFi";

/// The UNO R4 WiFi boards connected now.
pub fn usb_boards() -> Result<Vec<BoardInfo>, serialport::Error> {
    serialport::available_ports().map(boards_from_ports)
}

/// The UNO R4 WiFi boards in `ports`, one per device, sorted by port name.
pub fn boards_from_ports(ports: Vec<SerialPortInfo>) -> Vec<BoardInfo> {
    let mut boards: Vec<BoardInfo> = Vec::new();
    for port in ports {
        let SerialPortType::UsbPort(usb) = port.port_type else {
            continue;
        };
        if usb.vid != ARDUINO_USB_VID || !matches!(usb.pid, NATIVE_USB_PID | ESP32_BRIDGE_PID) {
            continue;
        }
        let name = callout_device(&port.port_name);
        if boards.iter().any(|board| board.port == name) {
            continue;
        }
        boards.push(BoardInfo {
            port: name,
            name: BOARD_NAME.into(),
            fqbn: UNO_R4_WIFI_FQBN.into(),
            serial_number: usb.serial_number,
            usb_vid: Some(usb.vid),
            usb_pid: Some(usb.pid),
        });
    }
    boards.sort_by(|left, right| left.port.cmp(&right.port));
    boards
}

/// `/dev/tty.X` becomes `/dev/cu.X`; any other name is unchanged.
fn callout_device(port: &str) -> String {
    match port.strip_prefix("/dev/tty.") {
        Some(device) => format!("/dev/cu.{device}"),
        None => port.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serialport::UsbPortInfo;

    fn usb(port: &str, vid: u16, pid: u16, serial: &str) -> SerialPortInfo {
        SerialPortInfo {
            port_name: port.into(),
            port_type: SerialPortType::UsbPort(UsbPortInfo {
                vid,
                pid,
                serial_number: Some(serial.into()),
                manufacturer: Some("Arduino".into()),
                product: Some("UNO R4 WiFi".into()),
            }),
        }
    }

    #[test]
    fn one_board_listed_as_call_out_and_dial_in_devices_is_one_board() {
        let boards = boards_from_ports(vec![
            usb("/dev/tty.usbmodem1101", 0x2341, 0x006D, "WVU1"),
            usb("/dev/cu.usbmodem1101", 0x2341, 0x006D, "WVU1"),
        ]);
        assert_eq!(
            boards,
            vec![BoardInfo {
                port: "/dev/cu.usbmodem1101".into(),
                name: "Arduino UNO R4 WiFi".into(),
                fqbn: "arduino:renesas_uno:unor4wifi".into(),
                serial_number: Some("WVU1".into()),
                usb_vid: Some(0x2341),
                usb_pid: Some(0x006D),
            }]
        );
        // A dial-in device listed alone is still reported by its call-out name.
        let alone = boards_from_ports(vec![usb("/dev/tty.usbmodem1101", 0x2341, 0x006D, "WVU1")]);
        assert_eq!(alone[0].port, "/dev/cu.usbmodem1101");
    }

    #[test]
    fn both_usb_modes_of_the_uno_r4_wifi_are_boards_and_nothing_else_is() {
        let boards = boards_from_ports(vec![
            usb("/dev/cu.usbmodem2201", 0x2341, 0x1002, "BRIDGE"),
            usb("/dev/cu.usbmodem1101", 0x2341, 0x006D, "WVU1"),
            // Another Arduino board, another vendor, and a non-USB port.
            usb("/dev/cu.usbmodem3301", 0x2341, 0x0043, "UNO_R3"),
            usb("/dev/cu.usbserial-10", 0x1A86, 0x7523, "CH340"),
            SerialPortInfo {
                port_name: "/dev/cu.Bluetooth-Incoming-Port".into(),
                port_type: SerialPortType::BluetoothPort,
            },
        ]);
        let ports: Vec<_> = boards.iter().map(|board| board.port.as_str()).collect();
        assert_eq!(ports, ["/dev/cu.usbmodem1101", "/dev/cu.usbmodem2201"]);
        assert_eq!(boards[1].usb_pid, Some(0x1002));
    }

    #[test]
    fn windows_port_names_pass_through_unchanged() {
        let boards = boards_from_ports(vec![usb("COM5", 0x2341, 0x006D, "WVU1")]);
        assert_eq!(boards[0].port, "COM5");
    }
}
