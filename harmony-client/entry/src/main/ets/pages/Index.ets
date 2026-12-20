import { router, promptAction } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { geoLocationManager } from '@kit.LocationKit';
import { DynamicQrError, NEED_CAPTCHA, YktApi } from '../common/Api';
import { webview } from '@kit.ArkWeb';
import { CloudClient, CloudScanWindow } from '../common/CloudClient';
import { scanBarcode } from '@kit.ScanKit';
import { CacheStore, CachedInfo } from '../common/FileCache';
import { Store } from '../common/Store';
import { AutoSignService } from '../common/AutoSign';
import { SignPrefs } from '../common/SignPrefs';
import { Account, Lesson, LessonEntry, LoginResult, Presentation, QrInfo } from '../common/Models';

@Entry
@Component
struct Index {
  @State lessons: Lesson[] = [];
  @State statusText: string = '';
  @State busy: boolean = false;
  @State signingId: string = '';
  @State accounts: Account[] = [];
  @State activeUid: string = '';
  @State activeName: string = '';
  @State showLogin: boolean = false;
  @State qrImage: string = '';
  @State loginStatus: string = '';
  @State showGeo: boolean = false;
  @State geoTitle: string = '';
  @State geoStatus: string = '';
  @State geoDetail: string = '';
  @State cached: CachedInfo[] = [];
  @State currentTab: number = 0;
  @State cloudStatus: string = '未登录';
  @State cloudReady: boolean = false;
  @State aiAuto: boolean = false;
  /** 登录方式：qr / password / sms。 */
  @State loginMode: string = 'qr';
  @State loginAccount: string = '';
  @State loginPassword: string = '';
  @State loginCode: string = '';
  @State loginBusy: boolean = false;
  @State showCaptcha: boolean = false;
  @State autoSign: boolean = false;
  @State patrolSign: boolean = false;
  @State signDelay: number = 30;

  private store: Store = Store.shared();
  private context: common.UIAbilityContext | null = null;
  private captchaTicket: string = '';
  private captchaRand: string = '';
  /** 验证码弹窗关闭后要接着执行的动作：true=发短信，false=登录。 */
  private pendingSmsSend: boolean = false;
  private webController: webview.WebviewController = new webview.WebviewController();
  private captchaBridge: CaptchaBridge = new CaptchaBridge();
  /** 代理和 console 兜底可能同时回报，只处理第一次。 */
  private captchaHandled: boolean = false;
  private loginTimer: number = -1;
  private loginGeneration: number = 0;
  private geoEntry: LessonEntry | null = null;
  /** 课堂列表请求序号与所属账号：切号后丢弃旧请求结果。 */
  private lessonsToken: number = 0;
  private lessonsAccount: string = '';
  /** 本地 Cookie 健康检查：epoch 用于丢弃更新 Cookie 前发出的旧检查结果。 */
  private cookieHealthBusy: boolean = false;
  private cookieHealthEpoch: number = 0;
  private cookieHealthKey: string = '';
  private cookieHealthDialogShowing: boolean = false;
  private cookieHealthTimer: number = -1;
  private cookieHealthShowTimer: number = -1;
  /** 当前清理或巡课签到前有待关闭的云端扫码窗口。 */
  private scanWindowId: string = '';
  private signBinding: boolean = false;
  private delayDialog: CustomDialogController | null = null;

  aboutToAppear(): void {
    this.captchaBridge.handler = (json: string) => {
      this.handleCaptchaPayload(json);
    };
    this.bootstrap();
  }

  aboutToDisappear(): void {
    this.stopLoginPolling();
    this.stopCookieTimer();
    this.clearCookieShowTimer();
  }

  onPageShow(): void {
    // 回到前台：同步自动签到，并在 1.5 秒后检查 Cookie 健康状态。
    this.refreshSignState();
    this.startCookieTimer();
    this.scheduleCookieCheck(1500);
  }

  onPageHide(): void {
    this.stopCookieTimer();
    this.clearCookieShowTimer();
  }

  private async bootstrap(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    this.context = context;
    await this.store.init(context);
    await CloudClient.shared().init(context);
    await SignPrefs.shared().init(context);
    this.syncAccounts();
    this.refreshCache();
    await this.refreshCloudState();
    await this.loadSignPrefs();
    await this.syncAutoSign();
    this.startCookieTimer();
    if (this.store.active() !== null) {
      await this.refreshLessons();
      const account = this.store.active();
      if (account !== null && !await CloudClient.shared().consentDecided(account.uid)) {
        this.showConsentDialog();
      }
    } else {
      this.statusText = '请先在「设置」里扫码登录';
    }
  }

  // ---------------- 自动签到 / 巡课签到 ----------------

  private async loadSignPrefs(): Promise<void> {
    const context = this.context;
    const account = this.store.active();
    if (context !== null) {
      await SignPrefs.shared().init(context);
    }
    const prefs = SignPrefs.shared();
    let auto = false;
    let patrol = false;
    let delay = 30;
    if (account !== null) {
      auto = await prefs.auto(account.uid);
      patrol = auto && await prefs.patrol(account.uid);
      delay = await prefs.delay(account.uid);
    }
    this.signBinding = true;
    this.autoSign = auto;
    this.patrolSign = patrol;
    this.signDelay = delay;
    this.signBinding = false;
  }

  private async syncAutoSign(): Promise<void> {
    const context = this.context;
    if (context === null) {
      return;
    }
    await AutoSignService.shared().sync(context);
  }

  private async refreshSignState(): Promise<void> {
    await this.loadSignPrefs();
    await this.syncAutoSign();
  }

  private signDelayDetail(): string {
    let suffix = '';
    if (!this.patrolSign) {
      suffix = this.autoSign ? '（巡课签到未开启，不会执行）' : '（自动签到已关闭）';
    }
    return '签到延迟 ' + this.signDelay + ' 秒' + suffix;
  }

  private async setAutoSign(enabled: boolean): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      this.autoSign = false;
      return;
    }
    if (enabled && !await SignPrefs.shared().ack(account.uid)) {
      // 首次开启：先让开关停在「开」的位置，等用户在风险弹窗里明确同意后再落地；
      // 取消时再恢复成关闭，确保开关视觉状态回退。
      this.autoSign = true;
      this.patrolSign = false;
      this.showAutoSignRisk(account.uid);
      return;
    }
    await this.applyAutoSign(account.uid, enabled);
  }

  private showAutoSignRisk(uid: string): void {
    promptAction.showDialog({
      title: '确认开启自动签到',
      message: '开启后，本机检测到正在进行的课堂时，会按设定延迟以「巡课」入口自动签到。\n\n'
        + '· 教师端考勤名单会把记录标为「巡课」，与扫码签到不同；\n'
        + '· 自动签到可能因网络、课堂状态或风控失败，不保证成功；\n'
        + '· 本机会保持自动签到服务运行，页面挂起、锁屏或退到后台仍会执行（通知栏会显示常驻通知）；\n'
        + '· 每节课每个账号只尝试一次，延迟越短写入越早。\n\n'
        + '请确认你了解并接受上述影响。',
      buttons: [
        { text: '取消', color: '#666666' },
        { text: '同意并开启', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        SignPrefs.shared().setAck(uid, true).then(() => {
          this.applyAutoSign(uid, true);
        });
      } else {
        this.loadSignPrefs();
      }
    }).catch(() => {
      this.loadSignPrefs();
    });
  }

  private async applyAutoSign(uid: string, enabled: boolean): Promise<void> {
    const prefs = SignPrefs.shared();
    await prefs.setAuto(uid, enabled);
    if (!enabled) {
      await prefs.setPatrol(uid, false);
    }
    await this.loadSignPrefs();
    await this.syncAutoSign();
    if (enabled) {
      promptAction.showToast({ message: '已开启自动签到，延迟 ' + this.signDelay + ' 秒' });
    } else {
      promptAction.showToast({ message: '已关闭自动签到' });
    }
  }

  private async setPatrolSign(enabled: boolean): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      this.patrolSign = false;
      return;
    }
    if (enabled && !this.autoSign) {
      promptAction.showToast({ message: '请先开启自动签到' });
      await this.loadSignPrefs();
      return;
    }
    await SignPrefs.shared().setPatrol(account.uid, enabled);
    await this.loadSignPrefs();
    await this.syncAutoSign();
    promptAction.showToast({ message: enabled ? '自动签到时将使用巡课入口' : '自动签到已停用巡课入口' });
  }

  private chooseSignDelay(): void {
    const account = this.store.active();
    if (account === null) {
      promptAction.showToast({ message: '请先登录' });
      return;
    }
    if (!this.autoSign || !this.patrolSign) {
      promptAction.showToast({ message: '请先开启自动签到与巡课签到' });
      return;
    }
    const uid = account.uid;
    this.delayDialog = new CustomDialogController({
      builder: SignDelayDialog({
        current: this.signDelay,
        onPick: (seconds: number) => {
          this.applySignDelay(uid, seconds);
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true
    });
    this.delayDialog.open();
  }

  private async applySignDelay(uid: string, seconds: number): Promise<void> {
    await SignPrefs.shared().setDelay(uid, seconds);
    await this.loadSignPrefs();
    promptAction.showToast({ message: '签到延迟已设为 ' + this.signDelay + ' 秒' });
  }

  // ---------------- Cookie 健康检查 ----------------

  private startCookieTimer(): void {
    if (this.cookieHealthTimer !== -1) {
      return;
    }
    this.cookieHealthTimer = setInterval(() => {
      this.checkCookieHealth();
    }, 60000);
  }

  private stopCookieTimer(): void {
    if (this.cookieHealthTimer !== -1) {
      clearInterval(this.cookieHealthTimer);
      this.cookieHealthTimer = -1;
    }
  }

  private clearCookieShowTimer(): void {
    if (this.cookieHealthShowTimer !== -1) {
      clearTimeout(this.cookieHealthShowTimer);
      this.cookieHealthShowTimer = -1;
    }
  }

  private scheduleCookieCheck(delayMs: number): void {
    this.clearCookieShowTimer();
    this.cookieHealthShowTimer = setTimeout(() => {
      this.cookieHealthShowTimer = -1;
      this.checkCookieHealth();
    }, delayMs);
  }

  private displayName(account: Account): string {
    const name = account.name.trim().length > 0 ? account.name.trim() : account.uid;
    const tail = account.uid.length > 6 ? account.uid.substring(account.uid.length - 6) : account.uid;
    return name + '（' + tail + '）';
  }

  /** 定时检查本机已共享账号的云端 Cookie 状态；失效时提示重新登录。 */
  private async checkCookieHealth(): Promise<void> {
    if (this.cookieHealthBusy) {
      return;
    }
    if (!await CloudClient.shared().configured()) {
      this.clearCookieAlert();
      return;
    }
    const checks: Account[] = [];
    for (const account of this.store.accounts) {
      if (await CloudClient.shared().consentAgreed(account.uid)
        && await CloudClient.shared().registered(account.uid)) {
        checks.push(account);
      }
    }
    if (checks.length === 0) {
      this.clearCookieAlert();
      return;
    }
    this.cookieHealthBusy = true;
    const epoch = this.cookieHealthEpoch;
    const invalid: string[][] = [];
    for (const account of checks) {
      try {
        const health = await CloudClient.shared().cookieHealth(account.uid);
        if (health.cookieInvalid) {
          invalid.push([account.uid, this.displayName(account), health.cookieRevision.toString()]);
        }
      } catch (error) {
        // 网络失败不误报失效
      }
    }
    this.cookieHealthBusy = false;
    if (epoch !== this.cookieHealthEpoch) {
      // 本轮检查发出后本地已更新/切换账号，丢弃旧结果。
      this.checkCookieHealth();
      return;
    }
    if (invalid.length === 0) {
      this.clearCookieAlert();
      return;
    }
    let key = '';
    let names = '';
    for (const row of invalid) {
      key += row[0] + ':' + row[2] + ';';
      if (names.length > 0) {
        names += '\n';
      }
      names += '· ' + row[1];
    }
    if (key === this.cookieHealthKey && this.cookieHealthDialogShowing) {
      return;
    }
    this.cookieHealthKey = key;
    const firstUid = invalid[0][0];
    const first = invalid[0];
    const message = invalid.length === 1
      ? '账号「' + first[1] + '」的雨课堂登录状态已过期，已被移出云端签到池。\n\n'
        + '请重新登录对应账号，完成后云端会自动恢复共享并清除本提醒。'
      : '以下账号的雨课堂登录状态已过期，已被移出云端签到池：\n' + names + '\n\n'
        + '请重新登录对应账号，完成后云端会自动恢复共享并清除本提醒。';
    this.cookieHealthDialogShowing = true;
    promptAction.showDialog({
      title: '云端共享登录已失效',
      message: message,
      buttons: [
        { text: '知道了', color: '#666666' },
        { text: '重新登录', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      this.cookieHealthDialogShowing = false;
      if (result.index === 1) {
        this.startReauth(firstUid);
      }
    }).catch(() => {
      this.cookieHealthDialogShowing = false;
    });
  }

  private clearCookieAlert(): void {
    this.cookieHealthKey = '';
  }

  /** 切到失效账号并拉起扫码登录，登录成功后同步新 Cookie 并刷新状态。 */
  private startReauth(uid: string): void {
    let exists = false;
    for (const account of this.store.accounts) {
      if (account.uid === uid) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      promptAction.showToast({ message: '本机已没有该账号，请扫码登录' });
      this.startLogin();
      return;
    }
    const active = this.store.active();
    if (active === null || active.uid !== uid) {
      this.store.activate(uid).then(() => {
        this.syncAccounts();
        this.lessonsToken++;
        this.lessonsAccount = '';
        this.lessons = [];
        this.statusText = '';
        this.cookieHealthEpoch++;
        this.clearCookieAlert();
        this.refreshSignState();
        this.refreshLessons();
        this.ensureCloudConsent();
        promptAction.showToast({ message: '已切换到待重新登录账号' });
        this.startLogin();
      });
    } else {
      this.startLogin();
    }
  }

  private refreshCache(): void {
    const context = this.context;
    if (context === null) {
      return;
    }
    this.cached = CacheStore.list(context);
  }

  private timeText(millis: number): string {
    const date = new Date(millis);
    const pad = (value: number): string => value < 10 ? '0' + value : value.toString();
    return (date.getMonth() + 1) + '-' + pad(date.getDate()) + ' ' +
      pad(date.getHours()) + ':' + pad(date.getMinutes());
  }

  private syncAccounts(): void {
    this.accounts = this.store.accounts.slice();
    this.activeUid = this.store.activeUid;
    const account = this.store.active();
    this.activeName = account === null ? '' : (account.name.length > 0 ? account.name : account.uid);
  }

  private switchAccount(uid: string): void {
    this.store.activate(uid).then(() => {
      this.syncAccounts();
      this.lessonsToken++;
      this.lessonsAccount = '';
      this.lessons = [];
      this.statusText = '';
      this.cookieHealthEpoch++;
      this.clearCookieAlert();
      this.refreshSignState();
      this.refreshLessons();
      this.ensureCloudConsent();
      this.scheduleCookieCheck(1500);
      promptAction.showToast({ message: '已切换账号' });
    });
  }

  /** 新账号或从未选择过共享方式时补一次授权询问，否则该账号不会进入云端代签池。 */
  private async ensureCloudConsent(): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      return;
    }
    if (!await CloudClient.shared().consentDecided(account.uid)) {
      this.showConsentDialog();
    }
  }

  private deleteAccount(uid: string): void {
    this.store.remove(uid).then(() => {
      this.syncAccounts();
      this.lessonsToken++;
      this.lessonsAccount = '';
      this.lessons = [];
      this.statusText = '';
      this.cookieHealthEpoch++;
      this.clearCookieAlert();
      this.refreshSignState();
      if (this.store.active() !== null) {
        this.refreshLessons();
        this.scheduleCookieCheck(1500);
      } else {
        this.statusText = '请先在「设置」里扫码登录';
      }
      promptAction.showToast({ message: '已删除账号' });
    });
  }

  private async refreshLessons(): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      this.statusText = '请先在「设置」里扫码登录';
      return;
    }
    const token = this.lessonsToken + 1;
    this.lessonsToken = token;
    this.busy = true;
    this.statusText = '正在读取课堂…';
    try {
      const rows = await YktApi.shared().activeLessons(account.cookie);
      // 切号后旧请求可能晚到：只接受当前账号、最新一次请求的结果
      if (token !== this.lessonsToken || this.store.active()?.uid !== account.uid) {
        return;
      }
      this.lessons = rows;
      this.lessonsAccount = account.uid;
      this.statusText = '';
      await this.syncCloudAll();
    } catch (error) {
      if (token !== this.lessonsToken || this.store.active()?.uid !== account.uid) {
        return;
      }
      this.statusText = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private async refreshCloudState(): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      this.cloudStatus = '未登录';
      this.cloudReady = false;
      this.aiAuto = false;
      return;
    }
    const agreed = await CloudClient.shared().consentAgreed(account.uid);
    const registered = await CloudClient.shared().registered(account.uid);
    if (agreed) {
      this.cloudStatus = registered ? '已共享到云端' : '已同意共享，等待同步…';
    } else if (await CloudClient.shared().consentDecided(account.uid)) {
      this.cloudStatus = '仅本地模式';
    } else {
      this.cloudStatus = '尚未选择共享方式';
    }
    this.cloudReady = agreed && registered;
    this.aiAuto = await CloudClient.shared().aiAuto(account.uid);
  }

  private classroomIds(lessons: Lesson[]): string[] {
    const ids: string[] = [];
    for (const lesson of lessons) {
      ids.push(lesson.id);
      const classroomId = lesson.classroomId;
      if (classroomId !== undefined && classroomId.length > 0) {
        ids.push(classroomId);
      }
    }
    return ids;
  }

  /** 把本机所有已授权账号的课堂池同步到云端。 */
  private async syncCloudAll(): Promise<void> {
    const active = this.store.active();
    // 当前账号看到的课堂要让本机所有账号都登记：
    // 同一台设备上的小号往往还没进过这节课，各自拉 on-lesson 会拿到空列表，导致代签池漏人。
    const activeIds = this.classroomIds(this.lessons);
    let synced = false;
    for (const account of this.store.accounts) {
      if (!await CloudClient.shared().consentAgreed(account.uid)) {
        continue;
      }
      const ids: string[] = activeIds.slice();
      if (active === null || account.uid !== active.uid) {
        try {
          const own = this.classroomIds(await YktApi.shared().activeLessons(account.cookie));
          for (const id of own) {
            if (ids.indexOf(id) < 0) {
              ids.push(id);
            }
          }
        } catch (error) {
          hilog.warn(0x0000, 'Hyacinthus', 'cloud sync %{public}s: own lessons failed %{public}s',
            account.uid, (error as Error).message);
        }
      }
      // 即使当前没有进行中的课堂也要注册：先拿到 clientToken，课堂列表由服务端按 Cookie 刷新。
      try {
        await CloudClient.shared().syncSession(account, ids);
        synced = true;
        hilog.info(0x0000, 'Hyacinthus', 'cloud sync ok %{public}s rooms=%{public}d',
          account.uid, ids.length);
      } catch (error) {
        // 网络恢复后再同步
        hilog.warn(0x0000, 'Hyacinthus', 'cloud sync failed %{public}s: %{public}s',
          account.uid, (error as Error).message);
      }
    }
    await this.refreshCloudState();
    if (synced) {
      // 新 Cookie 已在云端生效：推进版本，丢弃旧检查结果并重新查询状态。
      this.cookieHealthEpoch++;
      this.checkCookieHealth();
    }
  }

  private showConsentDialog(): void {
    const account = this.store.active();
    if (account === null) {
      return;
    }
    promptAction.showDialog({
      title: '云端共享说明',
      message: '开启共享后：\n\n'
        + '• 当前账号的雨课堂会话会被加密保存在自建服务；\n'
        + '• 同学扫到动态码时，云端会为同课堂成员自动签到；\n'
        + '• 共享会话可解锁 AI 辅助答题；\n'
        + '• 每次登录或切换账号都会自动同步最新会话；\n'
        + '• 可随时撤回，撤回后只保留本地功能。\n\n'
        + '不同意也可以继续使用本机签到、课件和 PDF 导出。',
      buttons: [
        { text: '仅本地', color: '#666666' },
        { text: '同意共享', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      const agree = result.index === 1;
      this.cookieHealthEpoch++;
      this.clearCookieAlert();
      CloudClient.shared().setConsent(account.uid, agree).then(() => {
        this.refreshCloudState();
        if (agree) {
          this.syncCloudAll();
        }
      });
    }).catch(() => {
    });
  }

  private async enterLesson(lesson: Lesson): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      promptAction.showToast({ message: '请先扫码登录' });
      return;
    }
    // 列表还是上一个账号的：不拿新账号的会话去签旧账号的课堂
    if (this.lessonsAccount.length > 0 && this.lessonsAccount !== account.uid) {
      promptAction.showToast({ message: '账号已切换，正在刷新课堂' });
      this.refreshLessons();
      return;
    }
    this.signingId = lesson.id;
    try {
      const entry = await YktApi.shared().checkin(lesson.id, account);
      this.store.entries.set(lesson.id, entry);
      router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
    } catch (error) {
      if (error instanceof DynamicQrError) {
        await this.startDynamicScan(lesson);
      } else {
        promptAction.showToast({ message: (error as Error).message });
      }
    } finally {
      this.signingId = '';
    }
  }

  private async signIn(lesson: Lesson): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      promptAction.showToast({ message: '请先扫码登录' });
      return;
    }
    this.signingId = lesson.id;
    try {
      if (await CloudClient.shared().registered(account.uid)) {
        try {
          const checkin = await CloudClient.shared().lastCheckin(account.uid);
          if (checkin !== null && checkin.ok && checkin.classroomId === lesson.id
            && Date.now() - checkin.at < 15 * 60 * 1000) {
            this.showCheckedInDialog(lesson);
            return;
          }
        } catch (error) {
          // 云端状态未知，继续本机签到
        }
      }
      const entry = await YktApi.shared().checkin(lesson.id, account);
      this.store.entries.set(lesson.id, entry);
      this.showCheckinResultDialog(lesson);
    } catch (error) {
      if (error instanceof DynamicQrError) {
        await this.startDynamicScan(lesson);
      } else {
        promptAction.showToast({ message: (error as Error).message });
      }
    } finally {
      this.signingId = '';
    }
  }

  private async revokeCloud(): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      return;
    }
    try {
      await CloudClient.shared().setAiAuto(account.uid, false);
    } catch (error) {
      // 离线时仅收回本机令牌
    }
    await CloudClient.shared().revokeServer(account.uid);
    await CloudClient.shared().revoke(account.uid);
    this.cookieHealthEpoch++;
    this.clearCookieAlert();
    await this.refreshCloudState();
    promptAction.showToast({ message: '已撤回云端共享' });
  }

  private async setAiAuto(enabled: boolean): Promise<void> {
    const account = this.store.active();
    if (account === null || !this.cloudReady) {
      return;
    }
    this.aiAuto = enabled;
    await CloudClient.shared().setAiAuto(account.uid, enabled);
    promptAction.showToast({ message: enabled ? '已开启云端自动答题' : '已关闭云端自动答题' });
  }

  private showCheckedInDialog(lesson: Lesson): void {
    promptAction.showDialog({
      title: '已签到',
      message: '云端已为当前账号完成签到。',
      buttons: [
        { text: '知道了', color: '#666666' },
        { text: '仍要扫码签到', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.startDynamicScan(lesson);
      }
    }).catch(() => {
    });
  }

  /**
   * 动态码签到入口：系统扫码框无法在底部放按钮，先在进入扫码前让用户选择
   * 「扫描二维码」或「使用巡课签到」。
   */
  private async startDynamicScan(lesson: Lesson): Promise<void> {
    if (this.store.active() === null) {
      promptAction.showToast({ message: '请先扫码登录' });
      return;
    }
    promptAction.showDialog({
      title: '需要验证签到',
      message: '雨课堂要求扫描课堂动态二维码，请选择签到方式：\n\n'
        + '· 扫描二维码：对准老师屏幕上的动态码；\n'
        + '· 使用巡课签到：无需扫码，但教师端会显示为「巡课」，且可能因网络或风控失败。',
      buttons: [
        { text: '取消', color: '#666666' },
        { text: '使用巡课签到', color: '#5B3FD9' },
        { text: '扫描二维码', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.confirmPatrolSign(lesson);
      } else if (result.index === 2) {
        this.startDynamicScanQr(lesson);
      }
    }).catch(() => {
    });
  }

  private confirmPatrolSign(lesson: Lesson): void {
    promptAction.showDialog({
      title: '使用巡课入口签到',
      message: '会以「巡课」身份写入考勤名单，教师端显示为巡课，且可能因网络、课堂状态或风控失败。确定现在签到吗？',
      buttons: [
        { text: '取消', color: '#666666' },
        { text: '签到', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.runPatrolSign(lesson);
      }
    }).catch(() => {
    });
  }

  private showCheckinResultDialog(lesson: Lesson): void {
    promptAction.showDialog({
      title: '签到结果',
      message: '雨课堂已接受签到请求，可以在教师名单核对考勤。',
      buttons: [
        { text: '知道了', color: '#666666' },
        { text: '仍要扫描二维码', color: '#5B3FD9' },
        { text: '打开网页', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.startDynamicScan(lesson);
      } else if (result.index === 2) {
        const context = this.context;
        if (context !== null) {
          context.openLink('https://www.yuketang.cn/lesson/student/v3/' + lesson.id)
            .catch(() => {
              promptAction.showToast({ message: '无法打开浏览器' });
            });
        }
      }
    }).catch(() => {
    });
  }

  /** 巡课签到成功后给出「进入课堂 / 仍要扫描二维码」选择；若之前有云端扫码窗口先关闭。 */
  private async runPatrolSign(lesson: Lesson): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      promptAction.showToast({ message: '请先扫码登录' });
      return;
    }
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.signingId = lesson.id;
    this.statusText = '正在使用巡课签到…';
    try {
      if (this.scanWindowId.length > 0) {
        await CloudClient.shared().closeScanWindow(account.uid, this.scanWindowId);
        this.scanWindowId = '';
      }
      const entry = await YktApi.shared().checkinByPatrol(lesson.id, account);
      this.store.entries.set(lesson.id, entry);
      this.statusText = '';
      promptAction.showToast({ message: '已通过巡课入口签到' });
      this.refreshLessons();
      this.showPatrolResultDialog(lesson);
    } catch (error) {
      this.statusText = '';
      promptAction.showToast({ message: (error as Error).message });
    } finally {
      this.busy = false;
      this.signingId = '';
    }
  }

  private showPatrolResultDialog(lesson: Lesson): void {
    promptAction.showDialog({
      title: '已通过巡课入口签到',
      message: '已以「巡课」身份写入考勤名单，可进入课堂，或仍用二维码扫码签到。',
      buttons: [
        { text: '仍要扫描二维码', color: '#5B3FD9' },
        { text: '进入课堂', color: '#5B3FD9' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 0) {
        this.startDynamicScan(lesson);
      } else {
        router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
      }
    }).catch(() => {
    });
  }

  /** 调用系统扫码，扫到动态码后让云端推进同一个 30 秒窗口；多人未完成时继续扫下一张。 */
  private async startDynamicScanQr(lesson: Lesson): Promise<void> {
    const account = this.store.active();
    const context = this.context;
    if (account === null || context === null) {
      return;
    }
    const uid = account.uid;
    let cloud = await CloudClient.shared().registered(uid);
    // 发起共享前把「当前课堂」写进本机所有已授权账号的云端池：
    // 其他账号往往还没进过这节课，按自己的 on-lesson 同步会漏掉它，fan-out 就只能签到自己。
    const ids = this.classroomIds(this.lessons);
    if (ids.indexOf(lesson.id) < 0) {
      ids.push(lesson.id);
    }
    if (lesson.classroomId !== undefined && lesson.classroomId.length > 0
      && ids.indexOf(lesson.classroomId) < 0) {
      ids.push(lesson.classroomId);
    }
    for (const member of this.store.accounts) {
      if (!await CloudClient.shared().consentAgreed(member.uid)) {
        continue;
      }
      try {
        await CloudClient.shared().syncSession(member, ids);
      } catch (error) {
        hilog.warn(0x0000, 'Hyacinthus', 'cloud presync %{public}s failed: %{public}s',
          member.uid, (error as Error).message);
      }
    }
    cloud = await CloudClient.shared().registered(uid);
    let lastCode = '';
    let windowId = '';
    for (let round = 0; round < 6; round++) {
      let code = '';
      try {
        const result = await scanBarcode.startScanForResult(context);
        code = result.originalValue;
      } catch (error) {
        return;
      }
      if (code.length === 0 || !code.includes('/api/v3/lesson/check-in/dynamic-qr-code')) {
        promptAction.showToast({ message: '不是课堂动态码' });
        return;
      }
      if (code === lastCode) {
        promptAction.showToast({ message: '请等二维码刷新后再扫' });
        continue;
      }
      lastCode = code;
      this.busy = true;
      this.statusText = '签到中…';
      // 第一次扫码开窗，之后每次二维码刷新都推进同一个 30 秒窗口，
      // 让云端用新码继续补签尚未签到的账号。
      const opened = await this.openScanWindow(uid, lesson.id, lesson.classroomId ?? '',
        code, windowId);
      windowId = opened === null ? '' : opened.sessionId;
      this.scanWindowId = windowId;
      // 本机账号没进云端代签池时，云端任务里不会有它，必须自己直接签；
      // 云端仍会按课堂池给其他账号代签，保证「一人扫码，全课堂受益」。
      let localEntry: LessonEntry | null = null;
      if (!cloud) {
        try {
          localEntry = await YktApi.shared().joinByDynamicQr(code, account);
        } catch (error) {
          hilog.warn(0x0000, 'Hyacinthus', 'local join failed: %{public}s',
            (error as Error).message);
        }
      }
      const polled = opened === null ? null : await this.pollScanWindow(uid, opened);
      const total = polled === null ? 0 : polled.total;
      const remaining = polled === null ? -1 : polled.remaining;
      const expiresInMs = polled === null ? 0 : polled.expiresInMs;
      const allDone = polled !== null && !polled.running && (total === 0 || remaining <= 0);
      if (allDone) {
        this.busy = false;
        this.statusText = '';
        promptAction.showToast({ message: '扫码完成' });
        if (localEntry !== null) {
          this.store.entries.set(lesson.id, localEntry);
          router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
        } else {
          await this.enterAfterCloudCheckin(lesson, account);
        }
        return;
      }
      if (polled === null) {
        // 云端不可用或窗口查询失败：本机兜底签到
        let entry = localEntry;
        if (entry === null) {
          try {
            entry = await YktApi.shared().joinByDynamicQr(code, account);
          } catch (error) {
            entry = null;
          }
        }
        if (entry !== null) {
          this.store.entries.set(lesson.id, entry);
          this.busy = false;
          this.statusText = '';
          promptAction.showToast({ message: '扫码完成' });
          router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
          return;
        }
      }
      this.busy = false;
      this.statusText = '';
      const roundNumber = round + 1;
      if (roundNumber >= 3) {
        // 同一个未签账号已扫满 3 轮二维码：主动关窗并收尾，不再继续等待。
        if (polled !== null) {
          await CloudClient.shared().closeScanWindow(uid, polled.sessionId);
          this.scanWindowId = '';
        }
        let selfOk = false;
        try {
          const mine = await CloudClient.shared().lastCheckin(uid);
          selfOk = mine !== null && (mine.ok || mine.ignored === true)
            && mine.at >= Date.now() - 120000;
        } catch (error) {
          selfOk = false;
        }
        if (selfOk) {
          promptAction.showToast({ message: '扫码完成' });
          if (localEntry !== null) {
            this.store.entries.set(lesson.id, localEntry);
            router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
          } else {
            await this.enterAfterCloudCheckin(lesson, account);
          }
        } else {
          promptAction.showToast({ message: '扫码窗口已关闭，可进入课堂' });
        }
        return;
      }
      if (expiresInMs > 0) {
        promptAction.showToast({ message: '已识别二维码，请继续对准屏幕等待下一张' });
      } else {
        promptAction.showToast({ message: '本轮扫码已结束，可进入课堂' });
        return;
      }
    }
    promptAction.showToast({ message: '扫码窗口关闭，可进入课堂' });
  }

  /** 开窗或推进窗口；窗口刚好过期时清掉 ID 重开一个，别让这一轮白扫。 */
  private async openScanWindow(uid: string, classroomId: string, poolId: string,
    code: string, sessionId: string): Promise<CloudScanWindow | null> {
    let current = sessionId;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        if (current.length === 0) {
          return await CloudClient.shared().startScanWindow(uid, classroomId, poolId, code);
        }
        return await CloudClient.shared().pushScanWindow(uid, current, code);
      } catch (error) {
        hilog.warn(0x0000, 'Hyacinthus', 'window upload failed(%{public}d): %{public}s',
          attempt, (error as Error).message);
        current = '';
      }
    }
    return null;
  }

  /** 等云端签完这一轮；最多 3.2 秒，避免拖过二维码有效期。 */
  private async pollScanWindow(uid: string, start: CloudScanWindow): Promise<CloudScanWindow> {
    let current: CloudScanWindow = start;
    for (let i = 0; i < 8; i++) {
      if (current.expiresInMs <= 0 || !current.running) {
        break;
      }
      await new Promise<void>((resolve) => setTimeout(() => resolve(), 400));
      try {
        current = await CloudClient.shared().scanWindow(uid, current.sessionId);
      } catch (error) {
        break;
      }
    }
    return current;
  }

  /** 云端已为该账号签到，补取课堂 entry 后进入。 */
  private async enterAfterCloudCheckin(lesson: Lesson, account: Account): Promise<void> {
    try {
      const entry = await YktApi.shared().checkin(lesson.id, account);
      this.store.entries.set(lesson.id, entry);
      router.pushUrl({ url: 'pages/LessonPage', params: { lessonId: lesson.id } });
    } catch (error) {
      promptAction.showToast({ message: '已签到，请重新进入课堂' });
    }
  }

  // ---------------- 手机号登录（短信 / 密码） ----------------

  private openCaptcha(sendSms: boolean): void {
    this.pendingSmsSend = sendSms;
    this.captchaHandled = false;
    this.showCaptcha = true;
  }

  private registerCaptchaProxy(): void {
    try {
      this.webController.registerJavaScriptProxy({
        object: this.captchaBridge,
        name: 'TCap',
        methodList: ['post'],
        asyncMethodList: []
      }, 'TCap', ['post']);
    } catch (error) {
      hilog.warn(0x0000, 'Hyacinthus', 'captcha proxy failed: %{public}s', (error as Error).message);
    }
  }

  private handleCaptchaPayload(json: string): void {
    if (this.captchaHandled) {
      return;
    }
    this.captchaHandled = true;
    // JS 代理回调可能不在 UI 线程，延迟一拍再改状态，保证界面能刷新。
    setTimeout(() => {
      try {
        const payload = JSON.parse(json) as CaptchaPayload;
        const ticket = payload.ticket !== undefined ? payload.ticket : '';
        if (ticket.length === 0) {
          this.showCaptcha = false;
          this.loginBusy = false;
          this.loginStatus = '已取消安全验证';
          return;
        }
        this.captchaTicket = ticket;
        this.captchaRand = payload.randstr !== undefined ? payload.randstr : '';
        this.showCaptcha = false;
        if (this.pendingSmsSend) {
          this.pendingSmsSend = false;
          this.sendSmsCode();
        } else {
          this.submitPhoneLogin();
        }
      } catch (error) {
        this.showCaptcha = false;
        this.loginBusy = false;
        this.loginStatus = '安全验证返回格式异常';
      }
    }, 0);
  }

  private sendSmsCode(): void {
    if (this.loginAccount.length === 0) {
      this.loginStatus = '请输入手机号';
      return;
    }
    this.loginBusy = true;
    this.loginStatus = '正在发送验证码…';
    YktApi.shared().sendSmsCode(this.loginAccount, this.captchaTicket, this.captchaRand)
      .then(() => {
        this.loginBusy = false;
        this.loginStatus = '验证码已发送，请查看短信';
      })
      .catch((error: Error) => {
        this.loginBusy = false;
        if (error.message === NEED_CAPTCHA) {
          this.captchaTicket = '';
          this.captchaRand = '';
          this.openCaptcha(true);
        } else {
          this.loginStatus = error.message;
        }
      });
  }

  private submitPhoneLogin(): void {
    if (this.loginBusy) {
      return;
    }
    if (this.loginAccount.length === 0) {
      this.loginStatus = '请输入手机号或邮箱';
      return;
    }
    if (this.loginMode === 'password' && this.loginPassword.length === 0) {
      this.loginStatus = '请输入密码';
      return;
    }
    if (this.loginMode === 'sms' && this.loginCode.length === 0) {
      this.loginStatus = '请输入短信验证码';
      return;
    }
    this.loginBusy = true;
    this.loginStatus = '正在登录…';
    const task = this.loginMode === 'password'
      ? YktApi.shared().loginByPassword(this.loginAccount, this.loginPassword,
        this.captchaTicket, this.captchaRand)
      : YktApi.shared().loginBySms(this.loginAccount, this.loginCode,
        this.captchaTicket, this.captchaRand);
    task.then((result: LoginResult) => {
      const account: Account = {
        uid: result.uid, name: result.name, school: result.school, cookie: result.cookie
      };
      this.store.saveAccount(account).then(() => {
        this.showLogin = false;
        this.showCaptcha = false;
        this.loginBusy = false;
        this.loginMode = 'qr';
        this.loginStatus = '';
        this.syncAccounts();
        this.lessonsToken++;
        this.lessonsAccount = '';
        this.cookieHealthEpoch++;
        this.clearCookieAlert();
        this.refreshSignState();
        this.refreshLessons();
        this.ensureCloudConsent();
        this.scheduleCookieCheck(1500);
        promptAction.showToast({ message: '登录成功' });
      }).catch((error: Error) => {
        this.loginBusy = false;
        this.loginStatus = '登录信息保存失败：' + error.message;
      });
    }).catch((error: Error) => {
      this.loginBusy = false;
      if (error.message === NEED_CAPTCHA) {
        this.captchaTicket = '';
        this.captchaRand = '';
        this.openCaptcha(false);
      } else {
        this.loginStatus = error.message;
      }
    });
  }

  // ---------------- 扫码登录 ----------------

  private startLogin(): void {
    this.stopLoginPolling();
    this.loginGeneration = this.loginGeneration + 1;
    const generation = this.loginGeneration;
    this.showLogin = true;
    this.qrImage = '';
    this.loginStatus = '正在生成二维码…';
    YktApi.shared().qrPreInfo().then((info: QrInfo) => {
      if (generation !== this.loginGeneration) {
        return;
      }
      this.qrImage = this.normalizeQr(info.image);
      this.loginStatus = '请用课堂 App 扫码';
      this.pollLogin(info.token, generation);
    }).catch((error: Error) => {
      if (generation !== this.loginGeneration) {
        return;
      }
      this.loginStatus = error.message;
    });
  }

  private normalizeQr(image: string): string {
    if (image.startsWith('data:') || image.startsWith('http')) {
      return image;
    }
    return 'data:image/png;base64,' + image;
  }

  private pollLogin(token: string, generation: number): void {
    this.clearLoginTimer();
    let busy = false;
    this.loginTimer = setInterval(() => {
      if (busy) {
        return;
      }
      busy = true;
      YktApi.shared().pollLogin(token).then((result) => {
        busy = false;
        if (generation !== this.loginGeneration) {
          return;
        }
        if (result === null) {
          return;
        }
        this.clearLoginTimer();
        const account: Account = {
          uid: result.uid, name: result.name, school: result.school, cookie: result.cookie
        };
        this.store.saveAccount(account).then(() => {
          if (generation !== this.loginGeneration) {
            return;
          }
          this.showLogin = false;
          this.syncAccounts();
          this.lessonsToken++;
          this.lessonsAccount = '';
          this.cookieHealthEpoch++;
          this.clearCookieAlert();
          this.refreshSignState();
          this.refreshLessons();
          this.ensureCloudConsent();
          this.scheduleCookieCheck(1500);
          promptAction.showToast({ message: '登录成功' });
        }).catch((error: Error) => {
          // 保存失败（例如密钥库异常）不能静默：否则扫码后界面毫无反应。
          this.loginStatus = '登录信息保存失败：' + error.message;
          this.stopLoginPolling();
        });
      }).catch((error: Error) => {
        busy = false;
        if (generation !== this.loginGeneration) {
          return;
        }
        this.loginStatus = error.message;
        this.stopLoginPolling();
      });
    }, 1500);
  }

  private clearLoginTimer(): void {
    if (this.loginTimer !== -1) {
      clearInterval(this.loginTimer);
      this.loginTimer = -1;
    }
  }

  private stopLoginPolling(): void {
    this.loginGeneration = this.loginGeneration + 1;
    this.clearLoginTimer();
  }

  // ---------------- 位置确认 ----------------

  private async openGeo(lesson: Lesson): Promise<void> {
    const account = this.store.active();
    if (account === null) {
      promptAction.showToast({ message: '请先扫码登录' });
      return;
    }
    this.geoTitle = lesson.title;
    this.geoStatus = '正在获取课堂状态…';
    this.geoDetail = '';
    this.showGeo = true;
    this.busy = true;
    try {
      const entry = await YktApi.shared().checkin(lesson.id, account);
      this.geoEntry = entry;
      const state = await YktApi.shared().geoState(entry, account);
      if (!state.active) {
        this.geoStatus = state.message;
        return;
      }
      this.geoStatus = '正在检查课堂资格…';
      const eligibility = await YktApi.shared().geoEligibility(entry, account);
      if (eligibility.code !== 0) {
        this.geoStatus = eligibility.message.length > 0 ? eligibility.message : '课堂资格校验失败';
        return;
      }
      this.geoStatus = '正在获取定位…';
      const location = await this.locate();
      const lat = location.latitude;
      const lng = location.longitude;
      const accuracy = location.accuracy;
      const distance = this.distance(lat, lng, state.centerLat, state.centerLng);
      this.geoDetail = '当前位置 ' + lat.toFixed(6) + ', ' + lng.toFixed(6) +
        '（精度约 ' + accuracy.toFixed(0) + ' 米）\n距课堂中心约 ' + distance.toFixed(0) +
        ' 米，允许范围 ' + state.radius + ' 米';
      this.geoStatus = '正在校验课堂范围…';
      await YktApi.shared().geoPreview(entry, account, lat, lng);
      if (distance > state.radius) {
        this.geoStatus = '未进入课堂范围（距离 ' + distance.toFixed(0) + ' 米，范围 ' + state.radius + ' 米）';
        return;
      }
      this.geoStatus = '正在提交…';
      const result = await YktApi.shared().geoSubmit(entry, account, lat, lng, accuracy, '');
      if (result.code === 0) {
        this.geoStatus = '已进入课堂';
        this.geoDetail = '位置 ' + lat.toFixed(6) + ', ' + lng.toFixed(6) +
          '\n距中心 ' + distance.toFixed(0) + ' 米';
      } else {
        this.geoStatus = result.message.length > 0 ? result.message : '提交失败（HTTP ' + result.status + '）';
      }
    } catch (error) {
      this.geoStatus = (error as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private async locate(): Promise<geoLocationManager.Location> {
    const context = getContext(this) as common.UIAbilityContext;
    const permissions: Permissions[] = ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'];
    const atManager = abilityAccessCtrl.createAtManager();
    const result = await atManager.requestPermissionsFromUser(context, permissions);
    let granted = false;
    for (const code of result.authResults) {
      if (code === 0) {
        granted = true;
      }
    }
    if (!granted) {
      throw new Error('未授予定位权限，无法完成位置确认');
    }
    const request: geoLocationManager.CurrentLocationRequest = {
      priority: geoLocationManager.LocationRequestPriority.FIRST_FIX,
      scenario: geoLocationManager.LocationRequestScenario.UNSET,
      timeoutMs: 15000,
      maxAccuracy: 200
    };
    return await geoLocationManager.getCurrentLocation(request);
  }

  private distance(lat1: number, lng1: number, lat2: number, lng2: number): number {
    const earth = 6371000;
    const rad = Math.PI / 180;
    const dLat = (lat2 - lat1) * rad;
    const dLng = (lng2 - lng1) * rad;
    const a = Math.sin(dLat / 2) * Math.sin(dLat / 2) +
      Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * Math.sin(dLng / 2) * Math.sin(dLng / 2);
    return earth * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  private cachedIds(): string[] {
    const ids: string[] = [];
    this.store.presentations.forEach((value: Presentation, key: string) => {
      ids.push(key);
    });
    return ids;
  }


  // ---------------- UI ----------------

  @Builder
  LessonCard(lesson: Lesson) {
    Column({ space: 10 }) {
      Text(lesson.title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .width('100%')
      Text(lesson.id)
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      Row({ space: 10 }) {
        Button(this.signingId === lesson.id ? '进入中…' : '进入课堂')
          .fontSize(14)
          .height(36)
          .onClick(() => {
            this.enterLesson(lesson);
          })
        Button('仅进入课堂')
          .fontSize(14)
          .height(36)
          .backgroundColor('#E8E0FF')
          .fontColor('#5B3FD9')
          .onClick(() => {
            this.signIn(lesson);
          })
        Button('位置确认')
          .fontSize(14)
          .height(36)
          .backgroundColor('#E8E0FF')
          .fontColor('#5B3FD9')
          .onClick(() => {
            this.openGeo(lesson);
          })
      }
      .width('100%')
    }
    .padding(16)
    .width('100%')
    .backgroundColor(Color.White)
    .borderRadius(16)
  }

  @Builder
  LessonsTab() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Text('正在上课').fontSize(22).fontWeight(FontWeight.Bold)
          Blank()
          Button('刷新').fontSize(14).height(32).onClick(() => {
            this.refreshLessons();
          })
        }
        .width('100%')
        .padding({ top: 8 })

        if (this.statusText.length > 0) {
          Text(this.statusText).fontSize(13).fontColor('#888888').width('100%')
        }
        if (this.activeName.length > 0) {
          Text('当前账号：' + this.activeName).fontSize(12).fontColor('#888888').width('100%')
        }
        if (this.busy) {
          LoadingProgress().width(36).height(36).alignSelf(ItemAlign.Center)
        }
        ForEach(this.lessons, (lesson: Lesson) => {
          this.LessonCard(lesson)
        }, (lesson: Lesson) => lesson.id)

        if (this.lessons.length === 0 && !this.busy) {
          Column({ space: 6 }) {
            Text('没有进行中的课堂').fontSize(16).fontWeight(FontWeight.Medium)
            Text('请确认已扫码登录，且老师已经开始授课').fontSize(13).fontColor('#888888')
          }
          .padding(16)
          .width('100%')
          .backgroundColor(Color.White)
          .borderRadius(16)
          .alignItems(HorizontalAlign.Start)
        }
      }
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor('#F5F5F7')
  }

  @Builder
  CoursewareTab() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Text('课件缓存').fontSize(22).fontWeight(FontWeight.Bold)
          Blank()
          Button('刷新').fontSize(14).height(32).onClick(() => {
            this.refreshCache();
          })
        }
        .width('100%')
        .padding({ top: 8 })

        Text('进入课堂后会自动缓存整份课件，离线也能查看').fontSize(13).fontColor('#888888').width('100%')

        ForEach(this.cached, (item: CachedInfo) => {
          Row({ space: 8 }) {
            Column({ space: 4 }) {
              Text(item.title).fontSize(16).fontWeight(FontWeight.Medium)
              Text(item.count + ' 页 · ' + this.timeText(item.savedAt)).fontSize(12).fontColor('#888888')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button('打开').fontSize(13).height(32).onClick(() => {
              router.pushUrl({
                url: 'pages/LessonPage',
                params: { lessonId: item.lessonId, offline: true }
              });
            })
            Button('删除').fontSize(13).height(32)
              .backgroundColor('#FFE9E9').fontColor('#C62828')
              .onClick(() => {
                const context = this.context;
                if (context !== null) {
                  CacheStore.remove(context, item.lessonId);
                  this.refreshCache();
                }
              })
          }
          .padding(16)
          .width('100%')
          .backgroundColor(Color.White)
          .borderRadius(16)
        }, (item: CachedInfo) => item.lessonId)

        if (this.cached.length === 0) {
          Column({ space: 6 }) {
            Text('暂无缓存的课件').fontSize(16).fontWeight(FontWeight.Medium)
            Text('进入任意课堂后会自动缓存').fontSize(13).fontColor('#888888')
          }
          .padding(16)
          .width('100%')
          .backgroundColor(Color.White)
          .borderRadius(16)
          .alignItems(HorizontalAlign.Start)
        }
      }
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor('#F5F5F7')
  }

  @Builder
  SettingsTab() {
    Scroll() {
      Column({ space: 12 }) {
        Text('设置').fontSize(22).fontWeight(FontWeight.Bold).width('100%').padding({ top: 8 })
        Column({ space: 8 }) {
          Text(this.activeName.length > 0 ? this.activeName : '未登录')
            .fontSize(17).fontWeight(FontWeight.Medium)
          Text(this.activeUid.length > 0 ? ('UID ' + this.activeUid) : '请扫码登录课堂账号')
            .fontSize(12).fontColor('#888888')
          Flex({ wrap: FlexWrap.Wrap }) {
            Button('扫码登录').fontSize(14).height(36).margin({ right: 10, top: 6 }).onClick(() => {
              this.startLogin();
            })
            Button('重新读取课堂').fontSize(14).height(36)
              .backgroundColor('#E8E0FF').fontColor('#5B3FD9')
              .margin({ right: 10, top: 6 })
              .onClick(() => {
                this.refreshLessons();
              })
            Button('清空课件缓存').fontSize(14).height(36)
              .backgroundColor('#F0F0F3').fontColor('#444444')
              .margin({ top: 6 })
              .onClick(() => {
                const context = this.context;
                if (context !== null) {
                  CacheStore.clear(context);
                  this.refreshCache();
                  promptAction.showToast({ message: '已清空课件缓存' });
                }
              })
          }
          .width('100%')
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Row() {
            Text('账号列表').fontSize(13).fontColor('#888888')
            Blank()
            Button('扫码添加').fontSize(12).height(28).onClick(() => {
              this.startLogin();
            })
          }
          .width('100%')

          ForEach(this.accounts, (account: Account) => {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(account.name.length > 0 ? account.name : account.uid).fontSize(15)
                Text('UID ' + account.uid).fontSize(11).fontColor('#999999')
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              if (account.uid === this.activeUid) {
                Text('使用中').fontSize(12).fontColor('#5B3FD9')
              } else {
                Button('切换').fontSize(12).height(28).onClick(() => {
                  this.switchAccount(account.uid);
                })
              }
              Button('删除').fontSize(12).height(28)
                .backgroundColor('#FFE9E9').fontColor('#C62828')
                .onClick(() => {
                  this.deleteAccount(account.uid);
                })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
          }, (account: Account) => account.uid)

          if (this.accounts.length === 0) {
            Text('还没有账号，点右上角「扫码添加」').fontSize(13).fontColor('#888888')
          }
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 8 }) {
          Text('云端共享').fontSize(13).fontColor('#888888')
          Text(this.cloudStatus).fontSize(15)
          Text('共享后，当前账号的雨课堂会话会加密保存在自建服务；同学扫到动态码时，'
            + '云端会为同课堂成员自动签到。可随时撤回，撤回后只保留本地功能。')
            .fontSize(12).fontColor('#888888')
          Row({ space: 10 }) {
            Button('隐私说明').fontSize(13).height(32).onClick(() => {
              this.showConsentDialog();
            })
            Button('撤回共享').fontSize(13).height(32)
              .backgroundColor('#F0F0F3').fontColor('#444444')
              .onClick(() => {
                this.revokeCloud();
              })
          }
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 8 }) {
          Text('课堂签到').fontSize(13).fontColor('#888888')
          Row() {
            Text('自动签到').fontSize(15)
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.autoSign })
              .enabled(this.activeUid.length > 0)
              .onChange((isOn: boolean) => {
                if (this.signBinding) {
                  return;
                }
                this.setAutoSign(isOn);
              })
          }
          .width('100%')
          Text('检测到正在上课的课堂后，按设定的延迟在本机自动签到；页面挂起或退到后台也会继续执行。'
            + '默认关闭，需同时开启巡课签到。')
            .fontSize(12).fontColor('#888888')

          Row() {
            Text('巡课签到').fontSize(15)
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.patrolSign })
              .enabled(this.autoSign)
              .onChange((isOn: boolean) => {
                if (this.signBinding) {
                  return;
                }
                this.setPatrolSign(isOn);
              })
          }
          .width('100%')
          Text('允许用「巡课」入口签到，不需要扫码。教师端名单会标成「巡课」，'
            + '关闭后自动签到不会执行。')
            .fontSize(12).fontColor('#888888')

          Text(this.signDelayDetail()).fontSize(14)
          Button('设置签到延迟').fontSize(13).height(32)
            .enabled(this.autoSign && this.patrolSign)
            .opacity(this.autoSign && this.patrolSign ? 1 : 0.45)
            .onClick(() => {
              this.chooseSignDelay();
            })
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 8 }) {
          Row() {
            Text('自动答题').fontSize(15)
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.aiAuto })
              .enabled(this.cloudReady)
              .onChange((isOn: boolean) => {
                this.setAiAuto(isOn);
              })
          }
          .width('100%')

          Text('开启后，云端会在你未打开风信子时用本账号自动作答。'
            + '需要云端 AI 权限（用动态码扫码入课后自动获得）。'
            + '可能答错、提交过快或触发风控，请自行评估风险。')
            .fontSize(12).fontColor('#888888')
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text('风信子 1.1.3（6）').fontSize(14).fontWeight(FontWeight.Medium)
          Text('开源许可：AGPL-3.0\n'
            + '云端功能需自行部署 server/ 服务，仓库不内置任何服务地址或密钥。')
            .fontSize(12).fontColor('#888888')
          Text('第三方组件：HarmonyOS 系统能力（Scan Kit 等）。\n'
            + '图标：Rednotes Moonlight。\n'
            + '雨课堂为学堂在线旗下产品，本项目与其无隶属关系。')
            .fontSize(12).fontColor('#888888')
        }
        .padding(16)
        .width('100%')
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)
      }
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor('#F5F5F7')
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Tabs({ barPosition: BarPosition.End, index: this.currentTab }) {
        TabContent() {
          this.LessonsTab()
        }.tabBar('上课')

        TabContent() {
          this.CoursewareTab()
        }.tabBar('课件')

        TabContent() {
          this.SettingsTab()
        }.tabBar('设置')
      }
      .width('100%')
      .height('100%')
      .onChange((index: number) => {
        this.currentTab = index;
        if (index === 1) {
          this.refreshCache();
        }
      })

      if (this.showLogin) {
        Column({ space: 12 }) {
          Text(this.loginMode === 'qr' ? '扫码登录'
            : (this.loginMode === 'password' ? '密码登录' : '验证码登录'))
            .fontSize(20).fontWeight(FontWeight.Bold)
          if (this.loginMode === 'qr') {
            if (this.qrImage.length > 0) {
              Image(this.qrImage).width(200).height(200).objectFit(ImageFit.Contain)
            } else {
              LoadingProgress().width(40).height(40)
            }
            Text(this.loginStatus).fontSize(13).fontColor('#888888').textAlign(TextAlign.Center)
            Row({ space: 12 }) {
              Button('密码登录').height(36).fontSize(14).onClick(() => {
                this.loginMode = 'password';
                this.loginStatus = '';
              })
              Button('验证码登录').height(36).fontSize(14).onClick(() => {
                this.loginMode = 'sms';
                this.loginStatus = '';
              })
            }
          } else {
            TextInput({ placeholder: '手机号或邮箱', text: this.loginAccount })
              .width('100%').height(44)
              .onChange((value: string) => {
                this.loginAccount = value;
              })
            if (this.loginMode === 'password') {
              TextInput({ placeholder: '密码', text: this.loginPassword })
                .width('100%').height(44).type(InputType.Password)
                .onChange((value: string) => {
                  this.loginPassword = value;
                })
            } else {
              Row({ space: 8 }) {
                TextInput({ placeholder: '短信验证码', text: this.loginCode })
                  .height(44).layoutWeight(1)
                  .onChange((value: string) => {
                    this.loginCode = value;
                  })
                Button('获取验证码').height(36).fontSize(13).onClick(() => {
                  this.sendSmsCode();
                })
              }.width('100%')
            }
            if (this.loginStatus.length > 0) {
              Text(this.loginStatus).fontSize(12).fontColor('#888888')
            }
            Row({ space: 16 }) {
              Button('取消').height(36).fontSize(14)
                .backgroundColor('#EEEEEE').fontColor('#333333')
                .onClick(() => {
                  this.loginMode = 'qr';
                  this.loginStatus = '';
                })
              Button(this.loginBusy ? '登录中…' : '登录').height(36).fontSize(14)
                .enabled(!this.loginBusy)
                .onClick(() => {
                  this.submitPhoneLogin();
                })
            }
          }
          if (this.loginMode === 'qr') {
            Button('关闭').width('60%').height(40).onClick(() => {
              this.stopLoginPolling();
              this.showLogin = false;
              this.loginMode = 'qr';
            })
          }
        }
        .padding(24)
        .width('86%')
        .backgroundColor(Color.White)
        .borderRadius(20)
      }

      if (this.showCaptcha) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Web({ src: $rawfile('captcha.html'), controller: this.webController })
            .width('100%')
            .height('100%')
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .userAgent('Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
              + '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36')
            .onControllerAttached(() => {
              this.registerCaptchaProxy();
            })
            .onPageEnd((event) => {
              hilog.info(0x0000, 'Hyacinthus', 'captcha page: %{public}s', event.url);
            })
            .onConsole((event) => {
              const text = event.message.getMessage();
              // JS 代理万一没生效，就从控制台兜底拿结果；日志里不再回显 ticket。
              const marker = 'captcha result: ';
              const at = text.indexOf(marker);
              if (at >= 0) {
                this.handleCaptchaPayload(text.substring(at + marker.length));
              }
              return false;
            })
          Button('取消')
            .height(32).fontSize(12)
            .backgroundColor('#CC222222').fontColor(Color.White)
            .margin({ top: 24, right: 16 })
            .onClick(() => {
              this.showCaptcha = false;
              this.loginBusy = false;
              this.loginStatus = '已取消安全验证';
            })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
      }

      if (this.showGeo) {
        Column({ space: 12 }) {
          Text('位置确认').fontSize(20).fontWeight(FontWeight.Bold)
          Text(this.geoTitle).fontSize(13).fontColor('#888888')
          Text(this.geoStatus).fontSize(16).width('100%')
          if (this.geoDetail.length > 0) {
            Text(this.geoDetail).fontSize(13).fontColor('#888888').width('100%')
          }
          if (this.busy) {
            LoadingProgress().width(30).height(30)
          }
          Button('关闭').width('60%').height(40).onClick(() => {
            this.showGeo = false;
          })
        }
        .padding(24)
        .width('82%')
        .backgroundColor(Color.White)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F5F7')
  }
}

class CaptchaBridge {
  handler: (json: string) => void = (json: string) => {};
  post(json: string): void {
    hilog.info(0x0000, 'Hyacinthus', 'captcha post len=%{public}d', json.length);
    this.handler(json);
  }
}

/** 签到延迟选择弹窗：每项独立成行，避免 ActionSheet 在平板/分屏下挤压重叠。 */
@CustomDialog
struct SignDelayDialog {
  controller?: CustomDialogController;
  current: number = 30;
  onPick: (seconds: number) => void = (seconds: number) => {};
  private readonly options: number[] = [25, 30, 45, 60, 90];

  private optionLabel(seconds: number): string {
    if (seconds === 25) {
      return '25 秒（最早）';
    }
    if (seconds === 30) {
      return '30 秒（推荐）';
    }
    if (seconds === 90) {
      return '90 秒（最稳）';
    }
    return seconds + ' 秒';
  }

  build() {
    Column({ space: 10 }) {
      Text('签到延迟')
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor('#222222')
        .width('100%')
      Text('延迟越短写入越早，越晚越稳。')
        .fontSize(13)
        .fontColor('#777777')
        .width('100%')
      ForEach(this.options, (seconds: number) => {
        Button(this.optionLabel(seconds))
          .fontSize(15)
          .height(46)
          .width('100%')
          .margin({ top: 2 })
          .backgroundColor(this.current === seconds ? '#E8E0FF' : '#F4F4F6')
          .fontColor(this.current === seconds ? '#5B3FD9' : '#222222')
          .onClick(() => {
            this.onPick(seconds);
            this.controller?.close();
          })
      }, (seconds: number) => seconds.toString())
      Button('取消')
        .fontSize(15)
        .height(44)
        .width('100%')
        .margin({ top: 6 })
        .backgroundColor(Color.Transparent)
        .fontColor('#666666')
        .onClick(() => {
          this.controller?.close();
        })
    }
    .padding(20)
    .width('88%')
    .constraintSize({ maxWidth: 420 })
    .backgroundColor(Color.White)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }
}

interface CaptchaPayload {
  ticket?: string;
  randstr?: string;
  error?: string;
}

