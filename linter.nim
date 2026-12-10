# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) Status Research & Development GmbH

import lint
import lint/checks

const fileHeader = """# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) Status Research & Development GmbH
"""

runLint:
  sources = ["."]
  ignoredPatterns = [
    "**/nimbledeps/**/*", "**/nimcache*/**", "./build/**/*", "./nim_runtime/**/*",
    "lsquic/lsquic_ffi.nim",
  ]

  step "License headers":
    ignoredPatterns = ["prelude.nim", "**/lsquic_ffi.nim"]
    check header:
      severity = error
      settings:
        header = fileHeader
        findingMsg = "missing or incorrect license header"
