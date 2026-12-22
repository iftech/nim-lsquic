# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) Status Research & Development GmbH

{.used.}

import chronos, chronos/unittest2/asynctests, results
import lsquic
import ./helpers/[address, certificate, clientserver, trackers]

initializeLsquic(true, true)

const dialTimeout = 5.seconds

proc tlsConfig(groups: seq[TLSGroup]): TLSConfig {.raises: [QuicConfigError].} =
  TLSConfig.new(
    testCertificate(),
    testPrivateKey(),
    makeAlpn(),
    Opt.some(defaultCertificateVerifier()),
    groups,
  )

proc connects(
    clientGroups: seq[TLSGroup], serverGroups: seq[TLSGroup]
): Future[bool] {.async.} =
  ## Whether a client and a server restricted to these key-exchange groups
  ## complete a handshake. An empty list is BoringSSL's default.
  let client = QuicClient.new(tlsConfig(clientGroups))
  let server = QuicServer.new(tlsConfig(serverGroups))
  let listener = server.listen(AutoAddressIP4)
  defer:
    await allFutures(client.stop(), listener.stop())

  let accepting = listener.accept()
  try:
    let outgoing = await client.dial(listener.localAddress()).wait(dialTimeout)
    let incoming = await accepting.wait(dialTimeout)
    outgoing.close()
    incoming.close()
    return true
  except DialError, AsyncTimeoutError:
    # a refused handshake, or one that only shows up as silence
    discard
  await accepting.cancelAndWait()
  false

suite "key exchange groups":
  teardown:
    checkTrackers()

  asyncTest "two default peers connect":
    check await connects(@[], @[])

  asyncTest "two hybrid-only peers connect":
    check await connects(@[TLSGroupX25519MLKEM768], @[TLSGroupX25519MLKEM768])

  asyncTest "two classical-only peers connect":
    check await connects(@[TLSGroupX25519], @[TLSGroupX25519])

  asyncTest "a default client connects to a hybrid-only server":
    check await connects(@[], @[TLSGroupX25519MLKEM768])

  asyncTest "a hybrid-only client connects to a default server":
    check await connects(@[TLSGroupX25519MLKEM768], @[])

  asyncTest "a hybrid-only server refuses a classical-only client":
    check not await connects(@[TLSGroupX25519], @[TLSGroupX25519MLKEM768])

  asyncTest "a hybrid-only client refuses a classical-only server":
    check not await connects(@[TLSGroupX25519MLKEM768], @[TLSGroupX25519])
