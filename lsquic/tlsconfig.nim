# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) Status Research & Development GmbH

import std/sets
import boringssl
import results
import ./[errors, certificateverifier, lsquic_ffi]

type TLSGroup* = distinct uint16
  ## A TLS key-exchange group, by its IANA "TLS Supported Groups" identifier.

proc `==`*(a, b: TLSGroup): bool {.borrow.}
proc `$`*(group: TLSGroup): string {.borrow.}

const
  TLSGroupX25519* = TLSGroup(29)
  TLSGroupX25519MLKEM768* = TLSGroup(0x11ec)

type TLSConfig* = ref object
  certVerifier*: Opt[CertificateVerifier]
  certificate*: seq[byte]
  key*: seq[byte]
  alpnWire*: string
  groups*: seq[TLSGroup]
    ## TLS key-exchange groups to offer and accept, most preferred first.
    ## Empty keeps BoringSSL's default list, which prefers X25519MLKEM768 and
    ## also accepts X25519, P-256 and P-384.

proc setGroups*(sslCtx: ptr SSL_CTX, groups: openArray[TLSGroup]): bool {.raises: [].} =
  ## Empty leaves the context unchanged; false means BoringSSL rejected the list.
  groups.len == 0 or
    SSL_CTX_set1_group_ids(
      sslCtx, cast[ptr uint16](addr groups[0]), csize_t(groups.len)
    ) == 1

proc validateGroups(groups: openArray[TLSGroup]) {.raises: [QuicConfigError].} =
  ## Validate against BoringSSL supported groups
  if groups.len == 0:
    return
  let probe = SSL_CTX_new(TLS_server_method())
  if probe.isNil:
    raise newException(QuicConfigError, "could not validate TLS key exchange groups")
  defer:
    SSL_CTX_free(probe)
  for i, group in groups:
    if group in groups.toOpenArray(0, i - 1):
      raise newException(QuicConfigError, "duplicate TLS key exchange group " & $group)
    if not probe.setGroups([group]):
      ERR_clear_error()
      raise
        newException(QuicConfigError, "unsupported TLS key exchange group " & $group)

proc new*(
    T: typedesc[TLSConfig],
    certificate: seq[byte] = @[],
    key: seq[byte] = @[],
    alpn: seq[string] = @[],
    certVerifier: Opt[CertificateVerifier] = Opt.none(CertificateVerifier),
    groups: seq[TLSGroup] = @[],
): T =
  # In a config, certificate and keys are optional, but if using them, both must
  # be specified at the same time
  if certificate.len != 0 or key.len != 0:
    if certificate.len == 0:
      raise newException(QuicConfigError, "certificate is required in TLSConfig")

    if key.len == 0:
      raise newException(QuicConfigError, "key is required in TLSConfig")

  var alpnWire = newString(0)
  var seen = initHashSet[string]()
  for a in alpn:
    if a.len == 0 or a.len > 255:
      raise
        newException(QuicConfigError, "ALPN protocol names must contain 1 to 255 bytes")
    if a in seen:
      raise newException(QuicConfigError, "ALPN protocol names must be unique")
    seen.incl(a)

    alpnWire.add chr(a.len)
    alpnWire.add a

  if alpnWire.len > high(uint16).int:
    raise newException(QuicConfigError, "ALPN protocol list is too long")

  validateGroups(groups)

  TLSConfig(
    alpnWire: alpnWire,
    certVerifier: certVerifier,
    certificate: certificate,
    key: key,
    groups: groups,
  )

proc new*(
    T: typedesc[TLSConfig],
    certificate: seq[byte] = @[],
    key: seq[byte] = @[],
    alpn: HashSet[string],
    certVerifier: Opt[CertificateVerifier] = Opt.none(CertificateVerifier),
): T {.deprecated: "use an ordered seq[string] for ALPN".} =
  var protocols: seq[string]
  for protocol in alpn:
    protocols.add(protocol)
  T.new(certificate, key, protocols, certVerifier)

proc toX509*(pemCertificate: seq[byte]): Result[ptr X509, string] =
  if pemCertificate.len == 0:
    return err("certificate is empty")

  let bio = BIO_new_mem_buf(addr pemCertificate[0], ossl_ssize_t(pemCertificate.len))
  if bio.isNil:
    return err("could not create x509 bio")

  let x509 = PEM_read_bio_X509(bio, nil, nil, nil)
  if BIO_free(bio) != 1:
    if not x509.isNil:
      X509_free(x509)
    return err("could not free x509 bio")
  if x509.isNil:
    return err("could not parse x509 certificate")
  ok(x509)

proc toPKey*(pemKey: seq[byte]): Result[ptr EVP_PKEY, string] =
  if pemKey.len == 0:
    return err("key is empty")

  let bio = BIO_new_mem_buf(addr pemKey[0], ossl_ssize_t(pemKey.len))
  if bio.isNil:
    return err("could not create pkey bio")

  let p = PEM_read_bio_PrivateKey(bio, nil, nil, nil)
  if BIO_free(bio) != 1:
    if not p.isNil:
      EVP_PKEY_free(p)
    return err("could not free pkey bio")
  if p.isNil:
    return err("could not parse private key")
  ok(p)
