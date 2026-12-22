/// Which build this is. A released build and a development build never share a folder, a port or a
/// link, so trying a change never touches the installed app.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Channel {
    Release,
    Dev,
}

impl Channel {
    /// Also the name of the data folder.
    pub fn app_name(self) -> &'static str {
        match self {
            Self::Release => "AgentTerm",
            Self::Dev => "AgentTerm Dev",
        }
    }

    pub fn default_port(self) -> u16 {
        match self {
            Self::Release => 7717,
            Self::Dev => 7718,
        }
    }

    pub fn link_scheme(self) -> &'static str {
        match self {
            Self::Release => "agentterm",
            Self::Dev => "agentterm-dev",
        }
    }
}

/// What a device needs to reach a host and pair with it, shown as a QR code or copied as a link.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PairingLink {
    /// Where the host is: `ws://name:port`, or whatever the network between the two goes by.
    pub url: String,
    pub code: String,
    /// The computer's name, for people.
    pub name: String,
}

impl PairingLink {
    pub fn to_url(&self, channel: Channel) -> String {
        // AgentTerm 0.15.2 reads a host and a port, and knows `ws` only.
        let place = match self
            .url
            .strip_prefix("ws://")
            .and_then(|address| address.rsplit_once(':'))
        {
            Some((host, port)) => format!("host={}&port={port}", escape(host)),
            None => format!("url={}", escape(&self.url)),
        };
        let (scheme, code, name) = (channel.link_scheme(), escape(&self.code), escape(&self.name));
        format!("{scheme}://pair?{place}&code={code}&name={name}")
    }

    /// Reads a link of either channel: a development app may pair with a released host.
    pub fn parse(url: &str) -> Option<Self> {
        let query = [Channel::Release, Channel::Dev]
            .iter()
            .find_map(|channel| url.strip_prefix(channel.link_scheme())?.strip_prefix("://pair?"))?;
        let value = |wanted: &str| {
            query.split('&').find_map(|item| {
                let (name, value) = item.split_once('=')?;
                (name == wanted)
                    .then(|| unescape(value))
                    .flatten()
                    .filter(|v| !v.is_empty())
            })
        };
        let url = match value("url") {
            Some(url) => url,
            None => format!("ws://{}:{}", value("host")?, value("port")?.parse::<u16>().ok()?),
        };
        let name = value("name").unwrap_or_else(|| url.clone());
        Some(Self {
            code: value("code")?,
            name,
            url,
        })
    }
}

fn escape(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            escaped.push(byte as char);
        } else {
            escaped.push_str(&format!("%{byte:02X}"));
        }
    }
    escaped
}

fn unescape(text: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.bytes();
    while let Some(byte) = rest.next() {
        if byte != b'%' {
            bytes.push(byte);
            continue;
        }
        let high = (rest.next()? as char).to_digit(16)?;
        let low = (rest.next()? as char).to_digit(16)?;
        bytes.push((high * 16 + low) as u8);
    }
    String::from_utf8(bytes).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_reads_back_as_written() {
        for url in [
            "ws://pc.tail1234.ts.net:7717",
            "wss://pc.example.com/agentterm?a=b&c",
        ] {
            let link = PairingLink {
                url: url.into(),
                code: "a-b_c".into(),
                name: "Máy ở nhà & PC".into(),
            };
            for channel in [Channel::Release, Channel::Dev] {
                assert_eq!(PairingLink::parse(&link.to_url(channel)), Some(link.clone()));
            }
        }
    }

    #[test]
    fn a_released_app_reads_a_link_to_a_private_network() {
        let link = PairingLink {
            url: "ws://pc.ts.net:7717".into(),
            code: "c".into(),
            name: "PC".into(),
        };
        assert_eq!(
            link.to_url(Channel::Release),
            "agentterm://pair?host=pc.ts.net&port=7717&code=c&name=PC"
        );
    }

    #[test]
    fn a_link_that_lacks_something_is_no_link() {
        assert_eq!(PairingLink::parse("agentterm://pair?host=pc&port=7717"), None);
        assert_eq!(PairingLink::parse("agentterm://pair?host=pc&port=x&code=1"), None);
        assert_eq!(PairingLink::parse("https://pair?host=pc&port=7717&code=1"), None);
        assert_eq!(
            PairingLink::parse("agentterm://pair?host=%G1&port=7717&code=1"),
            None
        );
    }
}
