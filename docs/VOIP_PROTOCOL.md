# VoxTranslate bidirectional VoIP protocol

VoxTranslate uses a secure WebSocket as the signaling and translation relay and
uses WebRTC `RTCPeerConnection` for the live peer audio path. The relay is not
hard-coded to a provider. It can be deployed with any service that implements
the messages below.

## Connection

The client opens a `wss://` URL and optionally sends a bearer token. It sends a
`ready` JSON message after the socket is open.

```json
{
  "type": "ready",
  "callID": "uuid",
  "source": "zh-Hans",
  "target": "en",
  "peerID": "customer-42",
  "role": "caller",
  "translate": true
}
```

`role` is `caller`, `callee`, or `listener`. A listener stays connected and
waits for a server-routed `incoming` event. `peerID` is application-defined and
can be a user id, room id, or phone number.

A caller with a `peerID` follows `ready` with a `dial` message using the same
fields. The relay uses it to route the call to that peer and then forwards the
Offer.

## Signaling messages

Every signaling message is a JSON object with `type` and `callID`.

- `incoming` tells a listener to show an incoming call. `source` contains the
  display handle. The server should send the offer after the user accepts.
- `offer` and `answer` carry the SDP in `sdp`.
- `ice` carries the candidate in `candidate`, with optional `sdpMid` and
  `sdpMLineIndex`.
- `connected` confirms the relay has joined both peers.
- `hangup` ends the call. `reason` is optional.
- `error` reports a recoverable server error in `reason`.

The client trickles ICE candidates as soon as they are generated. The server
must route an offer, answer, and ICE candidates to the other `callID` member.

## Translation messages

The relay may send partial or final text while the call is active.

```json
{
  "type": "translation",
  "callID": "uuid",
  "text": "Where is the rental desk?",
  "language": "en",
  "final": false
}
```

The relay receives local PCM to perform streaming speech recognition and
translation. Audio is sent as a binary WebSocket packet with a four-byte
big-endian metadata length, UTF-8 JSON metadata, then PCM16 little-endian
payload.

```json
{"type":"audio","callID":"uuid","sampleRate":48000,"channels":1}
```

To play translated speech on the other side, return the same packet layout with
`type` set to `translatedAudio`. `sampleRate` and `channels` must describe the
PCM payload. The relay should return short partial translations without waiting
for a complete paragraph, then send `final: true` when the segment is stable.

## Production requirements

The relay must use TLS, validate the bearer token, authorize `peerID`, limit
PCM packet size, and expire idle calls. STUN/TURN URLs are configured in the
app's call screen and passed to `RTCPeerConnection`. A TURN server is required
for users behind symmetric NAT or restrictive enterprise networks.

The in-app listener handles incoming calls while the app process is running.
Background ringing when the process has been terminated still needs a deployed
PushKit VoIP notification service and matching `aps-environment` entitlement.
