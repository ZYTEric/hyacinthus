import { common, wantAgent, WantAgent, Want } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { YktApi } from './Api';
import { SignPrefs } from './SignPrefs';
import { Store } from './Store';
import { Lesson } from './Models';

const POLL_MS: number = 3000;
const TAG: string = 'Hyacinthus';

/**
 * 本机自动签到：每 3 秒轮询进行中的课堂，首次看到课堂后按账号延迟以巡课入口签到。
 * 开启连续任务（DATA_TRANSFER + WantAgent 通知）尽量保持页面挂起 / 后台时继续运行；
 * 若系统拒绝后台任务或通知权限，则退回应用内计时器运行。
 */
export class AutoSignService {
  private static instance: AutoSignService | null = null;

  private timer: number = -1;
  private polling: boolean = false;
  private bgActive: boolean = false;
  private bgStarting: boolean = false;
  private currentUid: string = '';
  private firstSeen: Map<string, number> = new Map();
  private attempted: Set<string> = new Set();

  static shared(): AutoSignService {
    if (AutoSignService.instance === null) {
      AutoSignService.instance = new AutoSignService();
    }
    return AutoSignService.instance;
  }

  /** 按当前账号的开关同步运行状态。 */
  async sync(context: common.UIAbilityContext): Promise<void> {
    await SignPrefs.shared().init(context);
    const account = Store.shared().active();
    if (account === null) {
      await this.stop(context);
      return;
    }
    const prefs = SignPrefs.shared();
    const auto = await prefs.auto(account.uid);
    const patrol = await prefs.patrol(account.uid);
    if (auto && patrol) {
      this.start(context, account.uid);
    } else {
      await this.stop(context);
    }
  }

  isBackgroundRunning(): boolean {
    return this.bgActive;
  }

  private start(context: common.UIAbilityContext, uid: string): void {
    if (uid !== this.currentUid) {
      this.switchUser(uid);
    }
    if (this.timer === -1) {
      this.timer = setInterval(() => {
        this.pollOnce(context);
      }, POLL_MS);
      this.pollOnce(context);
    }
    if (!this.bgActive && !this.bgStarting) {
      this.ensureBackground(context);
    }
  }

  async stop(context: common.UIAbilityContext | null): Promise<void> {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.currentUid = '';
    this.firstSeen.clear();
    this.attempted.clear();
    if (this.bgActive && context !== null) {
      this.bgActive = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(context);
        hilog.info(0x0000, TAG, 'auto sign background stopped');
      } catch (error) {
        hilog.warn(0x0000, TAG, 'auto sign background stop failed: %{public}s',
          (error as Error).message);
      }
    } else {
      this.bgActive = false;
    }
  }

  private switchUser(uid: string): void {
    this.currentUid = uid;
    this.firstSeen.clear();
    this.attempted.clear();
  }

  /** 申请连续任务：DATA_TRANSFER + 点击通知回到首页的 WantAgent。 */
  private async ensureBackground(context: common.UIAbilityContext): Promise<void> {
    this.bgStarting = true;
    try {
      try {
        const enabled = await notificationManager.isNotificationEnabled();
        if (!enabled) {
          await notificationManager.requestEnableNotification(context);
        }
      } catch (error) {
        hilog.warn(0x0000, TAG, 'auto sign notification request failed: %{public}s',
          (error as Error).message);
      }
      const want: Want = {
        bundleName: 'com.hyacinthus.hmos',
        abilityName: 'EntryAbility'
      };
      const info: wantAgent.WantAgentInfo = {
        wants: [want],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0x51A7,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(context,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
      this.bgActive = true;
      hilog.info(0x0000, TAG, 'auto sign background running');
    } catch (error) {
      this.bgActive = false;
      // 后台任务不可用时退回应用内计时器，打开应用期间仍会执行。
      hilog.warn(0x0000, TAG, 'auto sign background unavailable: %{public}s',
        (error as Error).message);
    } finally {
      this.bgStarting = false;
    }
  }

  private async pollOnce(context: common.UIAbilityContext): Promise<void> {
    if (this.polling) {
      return;
    }
    this.polling = true;
    try {
      const account = Store.shared().active();
      if (account === null) {
        await this.stop(context);
        return;
      }
      const prefs = SignPrefs.shared();
      const auto = await prefs.auto(account.uid);
      const patrol = await prefs.patrol(account.uid);
      if (!auto || !patrol) {
        await this.stop(context);
        return;
      }
      if (this.currentUid !== account.uid) {
        this.switchUser(account.uid);
      }
      let lessons: Lesson[] = [];
      try {
        lessons = await YktApi.shared().activeLessons(account.cookie);
      } catch (error) {
        // 网络波动时下一轮再查
        hilog.warn(0x0000, TAG, 'auto sign poll failed: %{public}s', (error as Error).message);
        return;
      }
      const active = Store.shared().active();
      if (active === null || active.uid !== account.uid) {
        return;
      }
      const uid = account.uid;
      const now = Date.now();
      const delayMs = (await prefs.delay(uid)) * 1000;
      for (const lesson of lessons) {
        const key = uid + ':' + lesson.id;
        if (this.attempted.has(key)) {
          continue;
        }
        if (!this.firstSeen.has(key)) {
          this.firstSeen.set(key, now);
        }
      }
      for (const lesson of lessons) {
        const key = uid + ':' + lesson.id;
        if (this.attempted.has(key)) {
          continue;
        }
        const first = this.firstSeen.get(key);
        if (first === undefined) {
          continue;
        }
        const jitter = Math.abs(this.hashCode(lesson.id)) % 5000;
        if (now < first + delayMs - jitter) {
          continue;
        }
        // 每节课每个账号只尝试一次
        this.attempted.add(key);
        try {
          await YktApi.shared().checkinByPatrol(lesson.id, account);
          hilog.info(0x0000, TAG, 'auto sign ok lesson=%{private}s', lesson.id);
        } catch (error) {
          hilog.warn(0x0000, TAG, 'auto sign failed lesson=%{private}s: %{public}s',
            lesson.id, (error as Error).message);
        }
      }
    } finally {
      this.polling = false;
    }
  }

  private hashCode(text: string): number {
    let hash = 0;
    for (let i = 0; i < text.length; i++) {
      hash = ((hash << 5) - hash + text.charCodeAt(i)) | 0;
    }
    return hash;
  }
}
