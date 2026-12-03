// Upscaling of manga pages inside the app, for phones and tablets (Android, iOS), where the realesrgan-ncnn-vulkan
// program of the desktop cannot be started. The same network (Real-ESRGAN, model realesr-animevideov3) runs here
// through the ncnn library: on Android on the graphics chip through Vulkan (the phone's own driver), and on the
// processor when there is no usable Vulkan device; on iOS always on the processor (fetch-ncnn.sh says why). The model rides inside the app as a Qt resource
// (qt/models/), so nothing is downloaded.
//
// The Rust core keeps doing everything around it (which pages, the cache on the disk, one page at a time); it only
// calls the function registered here with rh_set_page_upscaler (src/mangaup.rs).
#include "pageupscale.h"

#include <cpu.h>
#include <net.h>
#if NCNN_VULKAN
#include <gpu.h>
#endif

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#ifndef PAGEUPSCALE_NO_QT
#include <QByteArray>
#include <QDebug>
#include <QFile>
#include <QImage>
#include <QImageReader>
#include <QImageWriter>
#include <QPainter>
#endif

namespace pageupscale {

namespace {

// Pixels read around each tile so its borders join without seams (the value realesrgan-ncnn-vulkan uses).
constexpr int kPrepad = 10;
// The biggest result made: a webtoon strip is tall, and its result is held whole in memory before it is written.
constexpr long long kMaxOutPixels = 48LL * 1000 * 1000;

struct Engine {
    ncnn::Net net;
    std::string model;
    int scale = 2;
    bool gpu = false;
    // ncnn may keep pointers into the weights it was given: they live as long as the network.
    std::vector<unsigned char> param, bin;
};

std::mutex g_mu;
std::unique_ptr<Engine> g_engine;
ModelLoader g_loader;
// -1 not known yet, 0 no usable device (or it failed once), 1 the graphics chip is used.
int g_gpu = -1;

void setErr(std::string &err, const std::string &why) { err = why; }

bool gpuUsable() {
#if NCNN_VULKAN
    if (g_gpu < 0) {
        g_gpu = 0;
        if (ncnn::create_gpu_instance() == 0 && ncnn::get_gpu_count() > 0) g_gpu = 1;
    }
    return g_gpu == 1;
#else
    return false;
#endif
}

bool loadEngine(const std::string &model, int scale, std::string &err) {
    if (g_engine && g_engine->model == model && g_engine->scale == scale && g_engine->gpu == gpuUsable()) return true;
    g_engine.reset();
    if (!g_loader) { setErr(err, "no model loader"); return false; }
    auto e = std::make_unique<Engine>();
    e->model = model;
    e->scale = scale;
    if (!g_loader(model, scale, e->param, e->bin) || e->param.empty() || e->bin.empty()) {
        setErr(err, "the model " + model + " x" + std::to_string(scale) + " is not in the app");
        return false;
    }
    e->param.push_back(0); // load_param_mem reads a C string
    e->gpu = gpuUsable();
    ncnn::Option &o = e->net.opt;
    o.use_vulkan_compute = e->gpu;
    o.num_threads = ncnn::get_big_cpu_count() > 0 ? ncnn::get_big_cpu_count() : 2;
    o.use_fp16_packed = true;
    o.use_fp16_storage = true;
    o.use_fp16_arithmetic = !e->gpu; // the processor: fp16 math where the chip has it (Apple, recent Android)
    if (e->net.load_param_mem(reinterpret_cast<const char *>(e->param.data())) != 0) {
        setErr(err, "the model's .param could not be read");
        return false;
    }
    if (e->net.load_model(e->bin.data()) <= 0) {
        setErr(err, "the model's .bin could not be read");
        return false;
    }
    g_engine = std::move(e);
    return true;
}

int autoTile(bool gpu) {
#if NCNN_VULKAN
    if (gpu) {
        const ncnn::VulkanDevice *d = ncnn::get_gpu_device();
        const uint32_t heap = d ? d->get_heap_budget() : 0; // MB
        if (heap > 1900) return 200;
        if (heap > 550) return 100;
        if (heap > 190) return 64;
        return 32;
    }
#endif
    (void)gpu;
    return 160;
}

// Runs the network over the picture tile by tile. False (and err) when ncnn failed.
bool runTiles(Engine &e, const unsigned char *rgb, int w, int h, int stride, int tile, unsigned char *out, int outStride,
              std::string &err) {
    const int s = e.scale;
    const float norm[3] = {1 / 255.f, 1 / 255.f, 1 / 255.f};
    const float denorm[3] = {255.f, 255.f, 255.f};
    for (int y0 = 0; y0 < h; y0 += tile) {
        const int y1 = std::min(y0 + tile, h);
        const int py0 = std::max(y0 - kPrepad, 0), py1 = std::min(y1 + kPrepad, h);
        for (int x0 = 0; x0 < w; x0 += tile) {
            const int x1 = std::min(x0 + tile, w);
            const int px0 = std::max(x0 - kPrepad, 0), px1 = std::min(x1 + kPrepad, w);
            ncnn::Mat in = ncnn::Mat::from_pixels_roi(rgb, ncnn::Mat::PIXEL_RGB, w, h, stride, px0, py0, px1 - px0, py1 - py0);
            in.substract_mean_normalize(nullptr, norm);
            ncnn::Extractor ex = e.net.create_extractor();
            ncnn::Mat res;
            if (ex.input("data", in) != 0 || ex.extract("output", res) != 0 || res.empty()) {
                setErr(err, "the network failed on a tile");
                return false;
            }
            if (res.w != (px1 - px0) * s || res.h != (py1 - py0) * s || res.c != 3) {
                setErr(err, "the network gave a tile of an unexpected size");
                return false;
            }
            res.substract_mean_normalize(nullptr, denorm);
            ncnn::Mat cut;
            ncnn::copy_cut_border(res, cut, (y0 - py0) * s, (py1 - y1) * s, (x0 - px0) * s, (px1 - x1) * s);
            cut.to_pixels(out + size_t(y0) * s * outStride + size_t(x0) * s * 3, ncnn::Mat::PIXEL_RGB, outStride);
        }
    }
    return true;
}

} // namespace

void setModelLoader(ModelLoader loader) {
    std::lock_guard<std::mutex> l(g_mu);
    g_loader = std::move(loader);
}

bool upscaleRgb(const unsigned char *rgb, int w, int h, int stride, const std::string &model, int scale, int tile,
                std::vector<unsigned char> &out, int &outW, int &outH, std::string &err, std::string *how) {
    std::lock_guard<std::mutex> l(g_mu);
    if (w <= 0 || h <= 0) { setErr(err, "empty picture"); return false; }
    if ((long long)w * h * scale * scale > kMaxOutPixels) { setErr(err, "the page is too large to upscale on this device"); return false; }
    for (int attempt = 0; attempt < 2; ++attempt) {
        if (!loadEngine(model, scale, err)) return false;
        Engine &e = *g_engine;
        const int t = tile > 0 ? tile : autoTile(e.gpu);
        outW = w * scale;
        outH = h * scale;
        out.assign(size_t(outW) * outH * 3, 0);
        std::string why;
        if (runTiles(e, rgb, w, h, stride, t, out.data(), outW * 3, why)) {
            if (how) {
                std::string dev = "processor";
#if NCNN_VULKAN
                if (e.gpu && ncnn::get_gpu_device()) dev = std::string("graphics chip (") + ncnn::get_gpu_info().device_name() + ")";
#endif
                *how = dev + ", tile " + std::to_string(t);
            }
            return true;
        }
        // A Vulkan driver that fails: the processor does it from now on.
        if (e.gpu) {
            g_gpu = 0;
            g_engine.reset();
            continue;
        }
        setErr(err, why);
        return false;
    }
    return false;
}

} // namespace pageupscale

#ifndef PAGEUPSCALE_NO_QT

// What the Rust core calls (src/mangaup.rs, NativeUpscaler): reads `input`, writes the result to `output`
// (WebP, else JPEG). 0 when done; otherwise the reason is in err.
extern "C" int rh_native_page_upscale(const char *input, const char *output, const char *model, int scale, int tile, char *err,
                                     int errLen) {
    auto fail = [&](const QString &why) {
        if (err && errLen > 0) std::snprintf(err, size_t(errLen), "%s", why.toUtf8().constData());
        qWarning().noquote() << "[upscale]" << why;
        return 1;
    };
    const auto t0 = std::chrono::steady_clock::now();
    QImageReader r(QString::fromUtf8(input));
    r.setAutoTransform(true);
    QImage img = r.read();
    if (img.isNull()) return fail("The page could not be read: " + r.errorString());
    if (img.hasAlphaChannel()) {
        // transparent parts become paper white
        QImage flat(img.size(), QImage::Format_RGB32);
        flat.fill(Qt::white);
        QPainter p(&flat);
        p.drawImage(0, 0, img);
        p.end();
        img = flat.convertToFormat(QImage::Format_RGB888);
    } else {
        img = img.convertToFormat(QImage::Format_RGB888);
    }
    std::vector<unsigned char> out;
    int ow = 0, oh = 0;
    std::string why, how;
    if (!pageupscale::upscaleRgb(img.constBits(), img.width(), img.height(), int(img.bytesPerLine()), model ? model : "", scale, tile,
                                 out, ow, oh, why, &how))
        return fail(QString::fromStdString("The upscaler failed: " + why));
    const QImage res(out.data(), ow, oh, ow * 3, QImage::Format_RGB888);
    const QString path = QString::fromUtf8(output);
    bool ok = false;
    {
        QImageWriter w(path, "webp");
        w.setQuality(90);
        ok = w.canWrite() && w.write(res);
    }
    if (!ok) {
        QFile::remove(path);
        QImageWriter w(path, "jpg");
        w.setQuality(92);
        ok = w.write(res);
        if (!ok) return fail("The result could not be written: " + w.errorString());
    }
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count();
    qInfo().noquote() << "[upscale]" << img.width() << "x" << img.height() << "->" << ow << "x" << oh << "in" << ms << "ms on the"
                      << QString::fromStdString(how);
    return 0;
}

void registerPageUpscaler() {
    // qt/models/<model>-x<scale>.param/.bin, packed as :/upscale/...
    pageupscale::setModelLoader([](const std::string &model, int scale, std::vector<unsigned char> &param, std::vector<unsigned char> &bin) {
        const QString base = QString(":/upscale/%1-x%2").arg(QString::fromStdString(model)).arg(scale);
        QFile p(base + ".param"), b(base + ".bin");
        if (!p.open(QIODevice::ReadOnly) || !b.open(QIODevice::ReadOnly)) return false;
        const QByteArray pa = p.readAll(), ba = b.readAll();
        param.assign(pa.begin(), pa.end());
        bin.assign(ba.begin(), ba.end());
        return true;
    });
    rh_set_page_upscaler(&rh_native_page_upscale);
}

#endif
