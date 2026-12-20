import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'hyacinthus_sign';
const MIN_DELAY: number = 25;
const MAX_DELAY: number = 90;
const DEFAULT_DELAY: number = 30;

/**
 * 自动签到 / 巡课签到开关与延迟；按账号隔离，默认全关。
 * 与 Android SignPrefs 对齐。
 */
export class SignPrefs {
  private static instance: SignPrefs | null = null;
  private data: preferences.Preferences | null = null;

  static shared(): SignPrefs {
    if (SignPrefs.instance === null) {
      SignPrefs.instance = new SignPrefs();
    }
    return SignPrefs.instance;
  }

  async init(context: common.Context): Promise<void> {
    if (this.data === null) {
      this.data = await preferences.getPreferences(context, STORE_NAME);
    }
  }

  private async value(key: string, fallback: string): Promise<string> {
    if (this.data === null) {
      return fallback;
    }
    return await this.data.get(key, fallback) as string;
  }

  private async put(key: string, value: string): Promise<void> {
    if (this.data === null) {
      return;
    }
    await this.data.put(key, value);
    await this.data.flush();
  }

  async auto(uid: string): Promise<boolean> {
    return await this.value('autoSign:' + uid, 'false') === 'true';
  }

  async setAuto(uid: string, enabled: boolean): Promise<void> {
    await this.put('autoSign:' + uid, enabled ? 'true' : 'false');
  }

  async patrol(uid: string): Promise<boolean> {
    return await this.value('patrolSign:' + uid, 'false') === 'true';
  }

  async setPatrol(uid: string, enabled: boolean): Promise<void> {
    await this.put('patrolSign:' + uid, enabled ? 'true' : 'false');
  }

  async delay(uid: string): Promise<number> {
    const raw = parseInt(await this.value('signDelay:' + uid, DEFAULT_DELAY.toString()));
    if (isNaN(raw)) {
      return DEFAULT_DELAY;
    }
    return Math.max(MIN_DELAY, Math.min(MAX_DELAY, raw));
  }

  async setDelay(uid: string, seconds: number): Promise<void> {
    const value = Math.max(MIN_DELAY, Math.min(MAX_DELAY, seconds));
    await this.put('signDelay:' + uid, value.toString());
  }

  async ack(uid: string): Promise<boolean> {
    return await this.value('autoSignAck:' + uid, 'false') === 'true';
  }

  async setAck(uid: string, acked: boolean): Promise<void> {
    await this.put('autoSignAck:' + uid, acked ? 'true' : 'false');
  }
}
