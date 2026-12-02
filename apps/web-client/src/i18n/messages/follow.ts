import { defineMessages } from "../define";

export const follow = defineMessages({
  en: {
    "follow.title": "Follow the operator",
    "follow.status.following": "Following {name}",
    "follow.status.local": "Following this computer",
    "follow.status.idle": "The view stays put while no one is operating",
    "follow.status.self": "You are operating, so you are not following anyone",
    "follow.status.paused": "Paused because you moved the view yourself",
    "follow.status.off": "With this off, the view never switches by itself",
    "follow.resumeRow": "Resume",
    "follow.resume": "Resume following",
    "follow.paused": "Paused following {name}",
    "follow.switched": "Following {name} to display {n}",
    "follow.name.local": "this computer",
    "follow.cancelRequest": "Cancel request",
  },
  zh: {
    "follow.title": "跟随操作者",
    "follow.status.following": "正在跟随 {name}",
    "follow.status.local": "正在跟随本机",
    "follow.status.idle": "没人操作时，画面保持不动",
    "follow.status.self": "你在操作，所以不跟随",
    "follow.status.paused": "已暂停，你手动调整了画面",
    "follow.status.off": "关闭后，画面不会自动切换",
    "follow.resumeRow": "恢复",
    "follow.resume": "恢复跟随",
    "follow.paused": "已暂停跟随 {name}",
    "follow.switched": "跟随 {name} 到显示器 {n}",
    "follow.name.local": "本机",
    "follow.cancelRequest": "取消请求",
  },
});
