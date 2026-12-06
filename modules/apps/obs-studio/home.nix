/*
  Package: obs-studio
  Description: Free and open source software for video recording and live streaming.
  Homepage: https://obsproject.com/
  Documentation: https://obsproject.com/kb/
  Repository: https://github.com/obsproject/obs-studio

  Summary:
    * Seeds a 60 fps hardware-encoded recording profile and a scene collection with game and screen capture scenes.

  Notes:
    * The profile records through VA-API on gpu.intel.vaapi.device when set, else through NVENC.
    * Each file is written only when absent, because OBS rewrites its own configuration.
    * An existing user.ini keeps its selected profile. To switch to Intel encoding, select Game-60fps-vaapi once from the OBS Profile menu.
    * The Game scene holds the obs-vkcapture source and the Screen scene holds an X11 screen capture.
    * Edit the profile or scenes in OBS itself; deleting a seeded file restores its defaults on the next switch.
*/
_: {
  flake.homeManagerModules.apps."obs-studio" =
    {
      config,
      osConfig,
      lib,
      pkgs,
      ...
    }:
    let
      nixosEnabled = lib.attrByPath [ "programs" "obs-studio" "extended" "enable" ] false osConfig;
      intelEncodeDevice = lib.attrByPath [ "gpu" "intel" "vaapi" "device" ] null osConfig;
      profile = if intelEncodeDevice == null then "Game-60fps" else "Game-60fps-vaapi";
      collection = "Game";
      obsDir = "${config.xdg.configHome}/obs-studio";
      recordingDir = "${config.home.homeDirectory}/Videos/obs";

      # Base and output sizes match songbird's only monitor.
      width = 2560;
      height = 1440;

      toIni = lib.generators.toINI { };

      userIni = pkgs.writeText "obs-user.ini" (toIni {
        General.FirstRun = true;
        Basic = {
          Profile = profile;
          ProfileDir = profile;
          SceneCollection = collection;
          SceneCollectionFile = "${collection}.json";
        };
      });

      basicIni = pkgs.writeText "obs-basic.ini" (toIni {
        General.Name = profile;
        Video = {
          BaseCX = width;
          BaseCY = height;
          OutputCX = width;
          OutputCY = height;
          FPSType = 0;
          FPSCommon = 60;
          ScaleType = "bicubic";
        };
        Audio = {
          SampleRate = 48000;
          ChannelSetup = "Stereo";
        };
        Output.Mode = "Advanced";
        AdvOut = {
          RecType = "Standard";
          RecFilePath = recordingDir;
          # Matroska survives a crash mid-recording; remux to MP4 from the File menu.
          RecFormat2 = "mkv";
          # Settings lists only the texture variant of the VA-API encoder; it
          # falls back to the copy encoder when OBS renders on another GPU.
          RecEncoder = if intelEncodeDevice == null then "obs_nvenc_h264_tex" else "ffmpeg_vaapi_tex";
          RecTracks = 1;
          RecRB = false;
        };
      });

      recordEncoder = pkgs.writeText "obs-record-encoder.json" (
        builtins.toJSON (
          if intelEncodeDevice == null then
            {
              rate_control = "CQP";
              cqp = 20;
              preset = "p5";
              tune = "hq";
              multipass = "disabled";
              profile = "high";
              bf = 2;
              keyint_sec = 0;
            }
          else
            {
              vaapi_device = intelEncodeDevice;
              rate_control = "CQP";
              qp = 20;
              # AV_PROFILE_H264_HIGH
              profile = 100;
              keyint_sec = 0;
            }
        )
      );

      source = id: name: settings: {
        inherit id name settings;
        versioned_id = id;
        enabled = true;
        muted = false;
        volume = 1.0;
        mixers = 0;
        sync = 0;
        flags = 0;
      };

      # One full-canvas item, so the capture scales to the output size.
      scene = name: sourceName: {
        id = "scene";
        versioned_id = "scene";
        inherit name;
        enabled = true;
        settings = {
          id_counter = 1;
          items = [
            {
              name = sourceName;
              id = 1;
              visible = true;
              locked = false;
              rot = 0.0;
              pos = {
                x = 0.0;
                y = 0.0;
              };
              scale = {
                x = 1.0;
                y = 1.0;
              };
              align = 5;
              bounds_type = 2;
              bounds_align = 0;
              bounds = {
                x = width * 1.0;
                y = height * 1.0;
              };
            }
          ];
        };
      };

      sceneCollection = pkgs.writeText "obs-scene-collection.json" (
        builtins.toJSON {
          name = collection;
          current_scene = "Game";
          current_program_scene = "Game";
          scene_order = [
            { name = "Game"; }
            { name = "Screen"; }
          ];
          DesktopAudioDevice1 =
            (source "pulse_output_capture" "Desktop Audio" { device_id = "default"; })
            // {
              mixers = 255;
            };
          sources = [
            # obs-vkcapture shows nothing until a game starts through obs-gamecapture.
            (scene "Game" "Game Capture")
            (scene "Screen" "Screen Capture")
            (source "vkcapture-source" "Game Capture" { show_cursor = true; })
            (source "xshm_input_v2" "Screen Capture" {
              screen = 0;
              show_cursor = true;
            })
          ];
        }
      );
    in
    {
      config = lib.mkIf nixosEnabled {
        home.activation."obs-studio-seed" = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          seed() {
            if [ ! -e "$2" ]; then
              run install -D -m 644 "$1" "$2"
            fi
          }
          run mkdir -p "${recordingDir}"
          seed ${userIni} "${obsDir}/user.ini"
          seed ${basicIni} "${obsDir}/basic/profiles/${profile}/basic.ini"
          seed ${recordEncoder} "${obsDir}/basic/profiles/${profile}/recordEncoder.json"
          seed ${sceneCollection} "${obsDir}/basic/scenes/${collection}.json"
        '';
      };
    };
}
