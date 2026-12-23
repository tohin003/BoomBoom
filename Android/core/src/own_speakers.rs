//! Does the sound certainly go to the loudspeakers built into a laptop? Only then may left and right be kept apart
//! (`boom_dsp_set_separation`): over headphones, or loudspeakers that stand further apart, it would spoil the picture.
//!
//! Windows has no one answer. What it says, and where that is written (learn.microsoft.com):
//!
//!   - The endpoint's form factor (PKEY_AudioEndpoint_FormFactor, `EndpointFormFactor`): HDMI and DisplayPort, a remote
//!     session, headphones and headsets have values of their own. "Speakers" proves nothing: USB boxes, Bluetooth
//!     boxes, virtual cables and a desktop's green jack say it, too.
//!   - The bus of the adapter (PKEY_Device_EnumeratorName, DEVPKEY_Device_EnumeratorName): HDAUDIO and INTELAUDIO are
//!     soldered in; USB, BTHENUM and BTHHFENUM (Bluetooth), SWD and ROOT (software) are not.
//!   - The jack behind the endpoint (`KSJACK_DESCRIPTION` through IDeviceTopology and IKsJackDescription). PortConnection
//!     is what the maker wrote into the codec about the pin: a jack, "a slot for an integrated device", both, or unknown.
//!     IsConnected is always true where the adapter cannot feel a plug.
//!   - The kind of computer (PowerDeterminePlatformRoleEx, `POWER_PLATFORM_ROLE`): mobile and slate are laptops and tablets.
//!     A desktop with a loudspeaker inside usually has a single one, and an all-in-one's stand at another angle.
//!   - Whether the headphone jack is an endpoint of its own. Some drivers have one endpoint for both and turn the sound over
//!     to the plug inside the codec, without a word to Windows. Where the same adapter (PKEY_DeviceInterface_FriendlyName)
//!     also lists headphones, plugged in or not (DEVICE_STATE_UNPLUGGED), a plug changes the endpoint, which is noticed.
//!
//! Whatever is missing or contradicts the rest means no: the song is then simply heard as it is.

/// `EndpointFormFactor`, `KSJACK_DESCRIPTION` and its enumerations count like this.
pub const FORM_SPEAKERS: u32 = 1;
pub const FORM_HEADPHONES: u32 = 3;
pub const FORM_HEADSET: u32 = 5;
const PORT_INTEGRATED: i32 = 1;
const LOCATION_PRIMARY_BOX: i32 = 0;
const LOCATION_INTERNAL: i32 = 1;
/// Unknown, a plug on the board, or "other analogue": what makers write for loudspeakers. Every other one is a socket.
const CONNECTIONS_INSIDE: [i32; 3] = [0, 3, 7];

/// One entry of `KSJACK_DESCRIPTION`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Jack {
    pub connection: i32,
    pub general_location: i32,
    pub port: i32,
    pub is_connected: bool,
}

/// What Windows says of the endpoint the sound goes to. The default is an endpoint nothing is known of.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Endpoint {
    pub is_laptop: bool,
    pub form_factor: Option<u32>,
    pub bus: String,
    pub jacks: Vec<Jack>,
    /// The same adapter has headphones as an endpoint of their own.
    pub has_headphones_apart: bool,
}

pub fn are_own_speakers(endpoint: &Endpoint) -> bool {
    let is_inside = |jack: &Jack| {
        jack.port == PORT_INTEGRATED
            && [LOCATION_PRIMARY_BOX, LOCATION_INTERNAL].contains(&jack.general_location)
            && CONNECTIONS_INSIDE.contains(&jack.connection)
            && jack.is_connected
    };
    endpoint.is_laptop
        && endpoint.form_factor == Some(FORM_SPEAKERS)
        && ["HDAUDIO", "INTELAUDIO"].iter().any(|bus| bus.eq_ignore_ascii_case(&endpoint.bus))
        && !endpoint.jacks.is_empty()
        && endpoint.jacks.iter().all(is_inside)
        && endpoint.has_headphones_apart
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A laptop's codec as makers set it up: the loudspeakers fixed, inside, "other analogue".
    fn laptop() -> Endpoint {
        Endpoint {
            is_laptop: true,
            form_factor: Some(FORM_SPEAKERS),
            bus: "HDAUDIO".into(),
            jacks: vec![Jack { connection: 7, general_location: 1, port: 1, is_connected: true }],
            has_headphones_apart: true,
        }
    }

    fn with_jack(change: impl FnOnce(&mut Jack)) -> Endpoint {
        let mut endpoint = laptop();
        change(&mut endpoint.jacks[0]);
        endpoint
    }

    const SOCKET: Jack = Jack { connection: 1, general_location: 0, port: 0, is_connected: true };

    #[test]
    fn a_laptops_own_loudspeakers_are_known() {
        let two_pairs = Endpoint { jacks: vec![laptop().jacks[0]; 2], ..laptop() };
        for own in [
            laptop(),
            Endpoint { bus: "INTELAUDIO".into(), ..laptop() },
            with_jack(|jack| (jack.connection, jack.general_location) = (0, 0)),
            two_pairs,
        ] {
            assert!(are_own_speakers(&own), "{own:?}");
        }
    }

    #[test]
    fn everything_else_is_not() {
        let others = [
            ("nothing known", Endpoint::default()),
            ("one endpoint for loudspeakers and jack", with_jack(|jack| jack.port = 2)),
            ("loudspeakers that may share a jack unseen", Endpoint { has_headphones_apart: false, ..laptop() }),
            ("a laptop's jack", Endpoint { jacks: vec![SOCKET], ..laptop() }),
            ("a laptop's headphones", Endpoint { form_factor: Some(FORM_HEADPHONES), jacks: vec![SOCKET], ..laptop() }),
            ("a second pin that is a jack", Endpoint { jacks: vec![laptop().jacks[0], SOCKET], ..laptop() }),
            ("a fixed device with a socket", with_jack(|jack| jack.connection = 1)),
            ("a docking station", with_jack(|jack| jack.general_location = 2)),
            ("nothing connected", with_jack(|jack| jack.is_connected = false)),
            ("a port of unknown kind", with_jack(|jack| jack.port = 3)),
            ("no word about the jack", Endpoint { jacks: vec![], ..laptop() }),
            ("no form factor", Endpoint { form_factor: None, ..laptop() }),
            ("no bus", Endpoint { bus: String::new(), ..laptop() }),
            ("a desktop's jack", Endpoint { is_laptop: false, jacks: vec![SOCKET], ..laptop() }),
            ("a desktop's own loudspeaker", Endpoint { is_laptop: false, ..laptop() }),
            ("HDMI or DisplayPort", Endpoint { form_factor: Some(9), jacks: vec![Jack { connection: 6, ..SOCKET }], ..laptop() }),
            ("USB loudspeakers", Endpoint { bus: "USB".into(), jacks: vec![], has_headphones_apart: false, ..laptop() }),
            ("USB loudspeakers that call themselves built in", Endpoint { bus: "USB".into(), ..laptop() }),
            ("a USB headset", Endpoint { bus: "USB".into(), form_factor: Some(FORM_HEADSET), ..laptop() }),
            ("a Bluetooth box", Endpoint { bus: "BTHENUM".into(), ..laptop() }),
            ("Bluetooth hands-free", Endpoint { bus: "BTHHFENUM".into(), form_factor: Some(FORM_HEADSET), ..laptop() }),
            ("a virtual cable", Endpoint { bus: "ROOT".into(), ..laptop() }),
            ("a virtual device", Endpoint { bus: "SWD".into(), ..laptop() }),
            ("a remote session", Endpoint { bus: "SWD".into(), form_factor: Some(0), jacks: vec![], ..laptop() }),
        ];
        for (what, endpoint) in others {
            assert!(!are_own_speakers(&endpoint), "{what}");
        }
    }
}
