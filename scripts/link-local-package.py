#!/usr/bin/env python3
"""Link a local Swift package under Packages/ to the VisionStage app target.

Usage: scripts/link-local-package.py <PackageFolderName> [<ProductName>]
It follows the same pattern Xcode used for RealityKitContent: a file reference
in the Packages group, an XCSwiftPackageProductDependency, and a build file in
the Frameworks phase. It is idempotent.
"""
import hashlib, re, sys, pathlib

proj = pathlib.Path(__file__).resolve().parent.parent / "VisionStage.xcodeproj/project.pbxproj"
pkg = sys.argv[1]
product = sys.argv[2] if len(sys.argv) > 2 else pkg
s = proj.read_text()
if f"productName = {product};" in s:
    print(f"{product} already linked"); sys.exit(0)

def oid(tag):
    return hashlib.sha1(f"{pkg}:{product}:{tag}".encode()).hexdigest()[:24].upper()
fref, dep, bfile = oid("fileref"), oid("dep"), oid("buildfile")

def insert_after(anchor, text):
    global s
    i = s.index(anchor) + len(anchor)
    s = s[:i] + text + s[i:]

insert_after("/* Begin PBXBuildFile section */\n",
    f"\t\t{bfile} /* {product} in Frameworks */ = {{isa = PBXBuildFile; productRef = {dep} /* {product} */; }};\n")
insert_after("/* Begin PBXFileReference section */\n",
    f"\t\t{fref} /* {pkg} */ = {{isa = PBXFileReference; lastKnownFileType = wrapper; path = {pkg}; sourceTree = \"<group>\"; }};\n")
insert_after("/* Begin XCSwiftPackageProductDependency section */\n",
    f"\t\t{dep} /* {product} */ = {{\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tproductName = {product};\n\t\t}};\n")
# Packages group children
m = re.search(r"/\* Packages \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n", s)
s = s[:m.end()] + f"\t\t\t\t{fref} /* {pkg} */,\n" + s[m.end():]
# Frameworks phase files
m = re.search(r"isa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = \d+;\n\t\t\tfiles = \(\n", s)
s = s[:m.end()] + f"\t\t\t\t{bfile} /* {product} in Frameworks */,\n" + s[m.end():]
# target packageProductDependencies
m = re.search(r"packageProductDependencies = \(\n", s)
s = s[:m.end()] + f"\t\t\t\t{dep} /* {product} */,\n" + s[m.end():]
proj.write_text(s)
print(f"linked {product}")
