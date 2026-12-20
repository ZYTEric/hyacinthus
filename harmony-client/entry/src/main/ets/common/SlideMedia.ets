import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { systemShare } from '@kit.ShareKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CacheStore } from './FileCache';

/**
 * 课件页图片的读取、保存到相册、系统分享，以及 AI 整图上传前的缩放压缩。
 */
export class SlideMedia {
  private static pad(value: number): string {
    return value < 10 ? '0' + value : value.toString();
  }

  private static timestamp(): string {
    const date = new Date();
    return date.getFullYear().toString() + SlideMedia.pad(date.getMonth() + 1) +
      SlideMedia.pad(date.getDate()) + '-' + SlideMedia.pad(date.getHours()) +
      SlideMedia.pad(date.getMinutes()) + SlideMedia.pad(date.getSeconds());
  }

  private static readFile(path: string): ArrayBuffer {
    const stat = fileIo.statSync(path);
    const buffer = new ArrayBuffer(stat.size);
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      fileIo.readSync(file.fd, buffer);
    } finally {
      fileIo.closeSync(file);
    }
    return buffer;
  }

  private static writeFile(path: string, bytes: ArrayBuffer): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, bytes);
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private static ensureDir(dir: string): void {
    if (!fileIo.accessSync(dir)) {
      fileIo.mkdirSync(dir, true);
    }
  }

  /** 优先读取本地缓存的课件图片，未缓存时再从网络下载。 */
  static async slideBytes(context: common.Context | null, cover: string): Promise<ArrayBuffer> {
    if (cover.length === 0) {
      throw new Error('没有可用的课件图片');
    }
    if (context !== null) {
      const path = CacheStore.imagePath(context, cover);
      if (fileIo.accessSync(path)) {
        try {
          return SlideMedia.readFile(path);
        } catch (error) {
          hilog.warn(0x0000, 'Hyacinthus', 'read cached slide failed: %{public}s',
            (error as Error).message);
        }
      }
    }
    return await CacheStore.download(cover);
  }

  private static tempFile(context: common.UIAbilityContext, bytes: ArrayBuffer,
    page: number, subDir: string): string {
    const dir = context.cacheDir + '/' + subDir;
    SlideMedia.ensureDir(dir);
    const path = dir + '/hyacinthus-' + SlideMedia.timestamp() + '-P' + page + '.jpg';
    SlideMedia.writeFile(path, bytes);
    return path;
  }

  private static fallbackSandbox(context: common.UIAbilityContext, path: string,
    bytes: ArrayBuffer): string {
    const dir = context.filesDir + '/saved';
    SlideMedia.ensureDir(dir);
    const name = path.substring(path.lastIndexOf('/') + 1);
    const target = dir + '/' + name;
    SlideMedia.writeFile(target, bytes);
    return target;
  }

  /**
   * 保存当前页到系统相册：通过 showAssetsCreationDialog 由用户确认保存，无需额外相册权限。
   * 返回 'album' 表示已写入相册；返回 '' 表示用户取消；返回其它字符串为应用沙箱兜底路径。
   */
  static async saveToAlbum(context: common.UIAbilityContext, cover: string,
    page: number): Promise<string> {
    const bytes = await SlideMedia.slideBytes(context, cover);
    const path = SlideMedia.tempFile(context, bytes, page, 'save');
    const fileName = 'hyacinthus-' + SlideMedia.timestamp() + '-P' + page + '.jpg';
    const config: photoAccessHelper.PhotoCreationConfig = {
      title: '风信子-' + SlideMedia.timestamp() + '-P' + page,
      fileNameExtension: 'jpg',
      photoType: photoAccessHelper.PhotoType.IMAGE,
      subtype: photoAccessHelper.PhotoSubtype.DEFAULT
    };
    let uris: string[] = [];
    try {
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      uris = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(path)], [config]);
    } catch (error) {
      hilog.warn(0x0000, 'Hyacinthus', 'save dialog failed: %{public}s',
        (error as Error).message);
      return SlideMedia.fallbackSandbox(context, fileName, bytes);
    }
    if (uris.length === 0) {
      return '';
    }
    try {
      const target = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE);
      try {
        fileIo.writeSync(target.fd, bytes);
        fileIo.fsyncSync(target.fd);
      } finally {
        fileIo.closeSync(target);
      }
      return 'album';
    } catch (error) {
      hilog.warn(0x0000, 'Hyacinthus', 'album write failed: %{public}s',
        (error as Error).message);
      return SlideMedia.fallbackSandbox(context, fileName, bytes);
    }
  }

  /** 调起系统分享面板分享当前页图片。 */
  static async share(context: common.UIAbilityContext, cover: string, page: number): Promise<void> {
    const bytes = await SlideMedia.slideBytes(context, cover);
    const path = SlideMedia.tempFile(context, bytes, page, 'share');
    const record: systemShare.SharedRecord = {
      utd: 'general.jpeg',
      uri: fileUri.getUriFromPath(path),
      title: '风信子课件 第 ' + page + ' 页',
      description: '第 ' + page + ' 页'
    };
    const data = new systemShare.SharedData(record);
    const options: systemShare.ShareControllerOptions = {
      previewMode: systemShare.SharePreviewMode.DEFAULT,
      selectionMode: systemShare.SelectionMode.SINGLE
    };
    const controller = new systemShare.ShareController(data);
    await controller.show(context, options);
  }

  /**
   * 整图上传：最长边限制 1280，JPEG 质量从 75 递减直到不超过 512 KB。
   */
  static async toDataUrl(bytes: ArrayBuffer): Promise<string> {
    const source = image.createImageSource(bytes);
    try {
      const info = await source.getImageInfo();
      const maxEdge = Math.max(info.size.width, info.size.height);
      const decodeOptions: image.DecodingOptions = {};
      if (maxEdge > 1280 && maxEdge > 0) {
        const scale = 1280 / maxEdge;
        decodeOptions.desiredSize = {
          width: Math.max(1, Math.round(info.size.width * scale)),
          height: Math.max(1, Math.round(info.size.height * scale))
        };
      }
      const pixelMap = await source.createPixelMap(decodeOptions);
      const packer = image.createImagePacker();
      try {
        let quality = 75;
        let packed: ArrayBuffer = await packer.packToData(pixelMap,
          { format: 'image/jpeg', quality: quality } as image.PackingOption);
        while (packed.byteLength > 512 * 1024 && quality > 40) {
          quality -= 10;
          packed = await packer.packToData(pixelMap,
            { format: 'image/jpeg', quality: quality } as image.PackingOption);
        }
        return 'data:image/jpeg;base64,' +
          new util.Base64Helper().encodeToStringSync(new Uint8Array(packed));
      } finally {
        try {
          await packer.release();
        } catch (error) {
          // 忽略释放失败
        }
        try {
          await pixelMap.release();
        } catch (error) {
          // 忽略释放失败
        }
      }
    } finally {
      try {
        await source.release();
      } catch (error) {
        // 忽略释放失败
      }
    }
  }
}
