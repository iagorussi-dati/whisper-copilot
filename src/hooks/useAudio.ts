import { useState, useEffect, useCallback } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type { AudioDevice, AudioLevelPayload, StatusPayload } from "../types";

export function useAudio() {
  const [devices, setDevices] = useState<AudioDevice[]>([]);
  const [micLevel, setMicLevel] = useState(0);
  const [monitorLevel, setMonitorLevel] = useState(0);
  const [micStatus, setMicStatus] = useState<StatusPayload["mic"]>("ok");
  const [monitorStatus, setMonitorStatus] = useState<StatusPayload["monitor"]>("ok");

  const listDevices = useCallback(async () => {
    const result = await invoke<AudioDevice[]>("list_audio_devices");
    setDevices(result);
    return result;
  }, []);

  const testDevice = useCallback(async (deviceId: string, deviceType: AudioDevice["deviceType"]) => {
    return invoke<number>("test_device", { deviceId, deviceType });
  }, []);

  useEffect(() => {
    const levelPromise = listen<AudioLevelPayload>("audio_level", (e) => {
      if (e.payload.source === "mic") setMicLevel(e.payload.level);
      else setMonitorLevel(e.payload.level);
    });

    const statusPromise = listen<StatusPayload>("status", (e) => {
      setMicStatus(e.payload.mic);
      setMonitorStatus(e.payload.monitor);
    });

    return () => {
      levelPromise.then((fn) => fn());
      statusPromise.then((fn) => fn());
    };
  }, []);

  return { devices, micLevel, monitorLevel, micStatus, monitorStatus, listDevices, testDevice };
}
