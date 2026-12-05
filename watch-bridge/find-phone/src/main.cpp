// SPDX-License-Identifier: GPL-3.0-or-later

#include <asteroidapp.h>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusMessage>
#include <QObject>
#include <QtQml>

class PhoneFinderController final : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString status READ status NOTIFY statusChanged)

public:
    explicit PhoneFinderController(QObject *parent = nullptr) : QObject(parent) {}

    QString status() const { return m_status; }

    Q_INVOKABLE void findPhone()
    {
        QDBusInterface service(
            QStringLiteral("org.asteroidos.btsyncd"),
            QStringLiteral("/org/asteroidos/btsyncd/service0/char1"),
            QStringLiteral("org.bluez.GattCharacteristic1"),
            QDBusConnection::systemBus()
        );
        if (!service.isValid()) {
            setStatus(QStringLiteral("Open AsteroidOS Sync on your iPhone first."));
            return;
        }

        const QDBusMessage reply = service.call(QStringLiteral("FindPhone"));
        if (reply.type() == QDBusMessage::ErrorMessage ||
            reply.arguments().isEmpty() ||
            !reply.arguments().first().toBool()) {
            setStatus(QStringLiteral("Connect AsteroidOS Sync on your iPhone first."));
            return;
        }

        setStatus(QStringLiteral("Your iPhone is ringing."));
    }

signals:
    void statusChanged();

private:
    void setStatus(const QString &status)
    {
        if (m_status == status)
            return;
        m_status = status;
        emit statusChanged();
    }

    QString m_status = QStringLiteral("Looking for your iPhone…");
};

int main(int argc, char *argv[])
{
    static PhoneFinderController controller;
    qmlRegisterSingletonInstance(
        "org.asteroid.sync.watchbridge", 1, 0,
        "PhoneFinder", &controller
    );
    return AsteroidApp::main(argc, argv);
}

#include "main.moc"
