# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) Status Research & Development GmbH 

import std/sets
import boringssl
import results
import ./[errors, certificateverifier, lsquic_ffi]

const
  # IANA "TLS Supported Groups" identifiers.
  GroupX25519* = 29'u16
  GroupX25519MLKEM768* = 0x11ec'u16

type TLSConfig* = ref object
  certVerifier*: Opt[CertificateVerifier]
  certificate*: seq[byte]
  key*: seq[byte]
  alpnWire*: string
  groups*: seq[uint16]
    ## TLS key-exchange groups to offer and accept, most preferred first, as
    ## IANA "TLS Supported Groups" identifiers. Empty keeps BoringSSL's
    ## default list, which prefers X25519MLKEM768 and also accepts X25519.

proc setGroups*(sslCtx: ptr SSL_CTX, groups: openArray[uint16]): bool =
  ## Restricts the key-exchange groups of `sslCtx` to `groups`. An empty list
  ## leaves the context as it is. Returns false if BoringSSL refuses the list.
  groups.len == 0 or
    SSL_CTX_set1_group_ids(sslCtx, unsafeAddr groups[0], csize_t(groups.len)) == 1

proc validateGroups(groups: openArray[uint16]) {.raises: [QuicConfigError].} =
  ## BoringSSL is the authority on which groups it supports, so ask it, on a
  ## context that is thrown away, instead of keeping a list of our own.
  if groups.len == 0:
    return
  let probe = SSL_CTX_new(TLS_server_method())
  if probe.isNil:
    raise newException(QuicConfigError, "could not validate TLS key exchange groups")
  let accepted = probe.setGroups(groups)
  SSL_CTX_free(probe)
  if not accepted:
    ERR_clear_error()
    raise newException(QuicConfigError, "unsupported TLS key exchange group")

proc new*(
    T: typedesc[TLSConfig],
    certificate: seq[byte] = @[],
    key: seq[byte] = @[],
    alpn: seq[string] = @[],
    certVerifier: Opt[CertificateVerifier] = Opt.none(CertificateVerifier),
    groups: seq[uint16] = @[],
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
