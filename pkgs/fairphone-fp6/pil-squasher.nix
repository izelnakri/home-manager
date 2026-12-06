# pil-squasher (linux-msm): joins a Qualcomm firmware split into .mdt + .bNN files into the one
# .mbn the mainline kernel's remoteproc loads. Used to build the Fairphone 6's firmware.
{ stdenv, fetchFromGitHub, lib }:
stdenv.mkDerivation {
  pname = "pil-squasher";
  version = "0-unstable-2024-06-11";
  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "pil-squasher";
    rev = "3c9f8b8756ba6e4dbf9958570fd4c9aea7a70cf4";
    hash = "sha256-MEW85w3RQhY3tPaWtH7OO22VKZrjwYUWBWnF3IF4YC0=";
  };
  makeFlags = [ "prefix=$(out)" ];
  meta = {
    description = "Convert split Qualcomm firmware (.mdt + .bNN) into one .mbn";
    homepage = "https://github.com/linux-msm/pil-squasher";
    license = lib.licenses.bsd3;
    platforms = lib.platforms.linux;
    mainProgram = "pil-squasher";
  };
}
