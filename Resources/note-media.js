function readBase64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(reader.error);
    reader.onload = () => resolve(reader.result.split(',')[1]);
    reader.readAsDataURL(blob);
  });
}

function isImageFile(file) {
  return file.type.startsWith('image/') || /\.(?:png|apng|jpe?g|jfif|jp2|jxl|gif|webp|avif|hei[cf]|tiff?|bmp|ico|svg)$/i.test(file.name);
}

async function importMedia(file, path) {
  if (isImageFile(file)) {
    return webkit.messageHandlers.imageImport.postMessage({file:path, name:file.name, mime:file.type, data:await readBase64(file)});
  }
  const post = message => webkit.messageHandlers.attachmentImport.postMessage({...message, file:path});
  const id = await post({action:'begin', name:file.name, mime:file.type, size:file.size});
  try {
    const chunkSize = 1024 * 1024;
    for (let at = 0; at < file.size; at += chunkSize) {
      await post({action:'chunk', id, data:await readBase64(file.slice(at, at + chunkSize))});
    }
    return await post({action:'finish', id});
  } catch (error) {
    await post({action:'cancel', id}).catch(() => {});
    throw error;
  }
}

document.addEventListener('error', event => {
  const player = event.target;
  if (player.tagName !== 'VIDEO' || !player.error || player.nextElementSibling?.classList.contains('video-error')) return;
  const status = document.createElement('small');
  status.className = 'video-error';
  status.textContent = player.error.code === 4 ? '当前系统无法播放此视频格式或编码。' : '视频读取失败，请检查附件。';
  player.after(status);
}, true);
