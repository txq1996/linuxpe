# linuxpe — 三架构维护盘构建
#
# 用法:
#   sudo make            # 全流程（rootfs → initrd → grub → iso → usb）
#   sudo make rootfs     # 只重建某个阶段
#   sudo make ARCH=x86_64 initrd
#
# 环境变量:
#   WORK        中间产物目录（默认 ~/linuxpe-work）
#   ARCH        单架构操作时指定
#   SIZE        USB 镜像大小（默认 640M）
#   GUI         GUI=1 时叠加图形桌面（XFCE，DESKTOP 默认 xfce）
#   ALPINE_BRANCH  版本线，默认 latest-stable（解析后落成具体分支 v3.x）
#   ALPINE_VER  固定 Alpine 版本（如 3.24.4）；留空则取该分支最新正式版
#   MIRROR      构建期下载源（默认腾讯云）
#   APK_MIRROR  镜像内 /etc/apk/repositories 的源（默认腾讯云）

SHELL := /bin/bash
ARCHES ?= x86_64 aarch64 loongarch64
ARCH   ?= x86_64
SIZE   ?= 640M

export WORK ALPINE_VER ALPINE_BRANCH MIRROR FALLBACK_MIRROR APK_MIRROR GUI DESKTOP TOOLS_TOKEN

.PHONY: all rootfs initrd grub iso usb one clean distclean help

all: rootfs initrd grub iso usb

rootfs:
	@for a in $(ARCHES); do \
		echo "=== rootfs $$a ==="; \
		./scripts/01-build-rootfs.sh $$a || exit 1; \
	done

initrd:
	@for a in $(ARCHES); do \
		echo "=== initrd $$a ==="; \
		./scripts/02-build-initrd.sh $$a || exit 1; \
	done

grub:
	./scripts/03-build-grub.sh $(ARCHES)

iso:
	./scripts/04-build-iso.sh all

usb:
	./scripts/05-mk-usb-img.sh $(SIZE) $(ARCHES)

# 单架构快捷方式：rootfs + initrd
one:
	./scripts/01-build-rootfs.sh $(ARCH)
	./scripts/02-build-initrd.sh $(ARCH)

clean:
	rm -rf $(WORK)/build $(WORK)/out

distclean: clean
	rm -rf $(WORK)/repo $(WORK)/dl $(WORK)/cache dist

help:
	@echo "目标: all rootfs initrd grub iso usb one clean distclean"
	@echo "变量: ARCHES='$(ARCHES)'  ARCH=$(ARCH)  SIZE=$(SIZE)  WORK=$(WORK)"
